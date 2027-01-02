import SwiftUI
import TVCore
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Drag payload for reordering subscription cards (#5911), kept distinct
/// from the plain-text address site cards drag. It travels as JSON so no
/// exported type has to be declared in the Info plists.
private struct SubscriptionDragPayload: Codable, Transferable {
    let address: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// When the viewer last used each subscription, by its list's origin: opening its sources' page or one of its sources is
/// noted here (per profile); playing from it is in the playback history already. The Sources shelf leads with the latest.
enum SubscriptionUse {
    private static let key = "sources.subscriptionUsed"
    private static let limit = 64

    @MainActor static func note(_ origin: URL?, now: Date = Date()) {
        guard let origin else { return }
        let defaults = Profiles.shared.currentDefaults
        var opened = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        opened[origin.absoluteString] = now.timeIntervalSince1970
        if opened.count > limit {
            for (old, _) in opened.sorted(by: { $0.value < $1.value }).prefix(opened.count - limit) { opened[old] = nil }
        }
        defaults.set(opened, forKey: key)
    }

    @MainActor static func latest(history: [PlaybackHistoryEntry]) -> [String: Date] {
        let opened = Profiles.shared.currentDefaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        var latest = opened.mapValues { Date(timeIntervalSince1970: $0) }
        for entry in history {
            let origin = entry.context.origin.absoluteString
            if latest[origin].map({ $0 < entry.updatedAt }) ?? true { latest[origin] = entry.updatedAt }
        }
        return latest
    }
}

/// How the Subscriptions section lists its cards (#7955). Display only: the order in `store.subscriptions` is the
/// order subscriptions merge in (an earlier subscription's source wins when two bring the same source), so sorting
/// the list must never change that array.
enum SubscriptionDisplaySort: String, CaseIterable, Identifiable {
    case custom, name, status, importTime
    var id: String { rawValue }
    var title: String {
        switch self {
        case .custom: L10n.text("Custom Order")
        case .name: L10n.text("Name")
        case .status: L10n.text("Status")
        case .importTime: L10n.text("Import Time")
        }
    }
    /// `entries` in the order shown: the stored order (as added, or as the viewer moved them), by name, by status (working first, refresh errors
    /// next, turned off last), or by when added (newest first).
    func sorted(_ entries: [SubscriptionEntry], hasError: @escaping (SubscriptionEntry) -> Bool) -> [SubscriptionEntry] {
        switch self {
        case .custom:
            return entries
        case .name:
            return entries.enumerated().sorted { a, b in
                let order = a.element.title.localizedStandardCompare(b.element.title)
                return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
            }.map(\.element)
        case .status:
            let rank: (SubscriptionEntry) -> Int = { !$0.enabled ? 2 : hasError($0) ? 1 : 0 }
            return entries.enumerated().sorted { a, b in
                let ra = rank(a.element), rb = rank(b.element)
                return ra == rb ? a.offset < b.offset : ra < rb
            }.map(\.element)
        case .importTime:
            // Those saved before the date was kept follow in their stored order: their last refresh says nothing about when
            // they were added, and would reshuffle the list each time.
            return entries.enumerated().sorted { a, b in
                switch (a.element.addedAt, b.element.addedAt) {
                case let (first?, second?) where first != second: return first > second
                case (.some, nil): return true
                case (nil, .some): return false
                default: return a.offset < b.offset
                }
            }.map(\.element)
        }
    }
}

/// Which subscriptions the Subscriptions section shows (#6467), beside its display sort: all, the ones on,
/// the ones off, or only the ones with a refresh error. Display only, like the sort.
enum SubscriptionStatusFilter: String, CaseIterable, Identifiable {
    case all, on, off, problems
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: L10n.text("All")
        case .on: L10n.text("On")
        case .off: L10n.text("Off")
        case .problems: L10n.text("Problems")
        }
    }
    func keeps(_ entry: SubscriptionEntry, hasError: Bool) -> Bool {
        switch self {
        case .all: true
        case .on: entry.enabled
        case .off: !entry.enabled
        case .problems: hasError
        }
    }
}

/// Finding one subscription in a long list (#11775): a directory (多仓) adds every subscription it
/// lists, switched off, so the list can run to hundreds with no way to reach one by name. Matches
/// what the card shows and what tells same-named subscriptions apart: its title, the viewer's
/// note and its address.
enum SubscriptionSearch {
    static func matches(_ entry: SubscriptionEntry, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return entry.title.localizedCaseInsensitiveContains(needle)
            || entry.note.localizedCaseInsensitiveContains(needle)
            || entry.address.localizedCaseInsensitiveContains(needle)
    }
}

#if !os(tvOS)
/// A subscription with just one live playlist opens on it, imported or remote (#11348);
/// a single site opens directly only from an imported file. Count the whole document before
/// hiding sources or turning off part of the subscription.
enum LocalSubscriptionSource {
    case playlist(LiveSource)
    case site(Site)

    init?(_ entry: SubscriptionEntry, document: Subscription, group: SourceGroup?, imported: Bool, liveHidden: (LiveSource) -> Bool) {
        guard entry.enabled else { return nil }
        if document.sites.isEmpty, document.lives.count == 1, let live = document.lives.first,
           entry.liveEnabled, !live.isBuiltIn, !liveHidden(live) {
            self = .playlist(live)
        } else if imported, document.lives.isEmpty, document.sites.count == 1, entry.sitesEnabled,
                  let group, group.kind == .subscription(entry.address), group.sites.count == 1, let site = group.sites.first {
            // The visible group's copy carries the merged key and the spider it came with.
            self = .site(site)
        } else {
            return nil
        }
    }
}

private struct LocalSubscriptionPage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let address: String

    var body: some View {
        let entry = store.subscriptions.first { $0.address == address }
        // Settings can turn off the subscription or just its sources while this page is open.
        if let entry, store.subscriptionErrors[address] == nil, let document = store.documents[address], let config = store.subscription,
           let source = LocalSubscriptionSource(entry, document: document,
                                                // Only an imported file opens on its one site.
                                                group: ImportedFiles.isImported(address) ? store.sourceGroups(includeHidden: false).first { $0.id == address } : nil,
                                                imported: ImportedFiles.isImported(address),
                                                liveHidden: store.hiddenLiveSources.contains) {
            // Replacing a file keeps its address, but the channels or videos need to load again.
            switch source {
            case .playlist(let live):
                ChannelListView(source: live, subscriptionAddress: address)
                    .id(document.importedAt)
                    .subscriptionSettings(entry)
                    .onAppear { SubscriptionUse.note(document.origin) }
            case .site(let site):
                SiteView(site: site, origin: config.origin, jarURL: config.spiderURL, subscriptionEntry: entry)
                    .id(document.importedAt)
            }
        } else if entry != nil {
            SitesView(only: address)
        } else {
            // As in SitesView, wait until the settings page that removed the subscription has closed.
            Color.clear.onAppear { dismiss() }
        }
    }
}

extension View {
    /// Keep the slider button from the sources page when the subscription opens straight on its source.
    func subscriptionSettings(_ entry: SubscriptionEntry?) -> some View {
        toolbar {
            if let entry {
                ToolbarItem(placement: .primaryAction) {
                    RouteLink { SubscriptionDetailView(entry: entry) } label: {
                        Label(L10n.text("Subscription Settings"), systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("sources.subscription.settings")
                    #if os(macOS)
                    .help(L10n.text("Subscription Settings"))
                    #endif
                }
            }
        }
    }
}

/// A subscription card dragged onto another takes its place in the list, or onto a group card files its sources there (#11123).
private struct SubscriptionReordering: ViewModifier {
    let address: String
    let canDrag: Bool
    let canReorder: Bool
    @Binding var target: String?
    let move: (String) -> Void
    func body(content: Content) -> some View {
        let draggable = Group {
            if canDrag { content.draggable(SubscriptionDragPayload(address: address)) } else { content }
        }
        if canReorder {
            draggable
                .dropDestination(for: SubscriptionDragPayload.self) { items, _ in
                    target = nil
                    guard items.count == 1, let dragged = items.first?.address, dragged != address else { return false }
                    withAnimation { move(dragged) }
                    return true
                } isTargeted: { targeted in
                    if targeted { target = address } else if target == address { target = nil }
                }
                .overlay {
                    if target == address {
                        RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                    }
                }
        } else {
            draggable
        }
    }
}

/// Drops a dragged subscription onto a user-created group card to move all of its browsable sources in (#11123).
private struct FolderDropTarget: ViewModifier {
    let folderID: String?
    @Binding var target: String?
    let accept: (String) -> Bool
    func body(content: Content) -> some View {
        if let folderID {
            content
                .dropDestination(for: SubscriptionDragPayload.self) { items, _ in
                    target = nil
                    guard items.count == 1, let dragged = items.first?.address else { return false }
                    return accept(dragged)
                } isTargeted: { targeted in
                    if targeted { target = folderID } else if target == folderID { target = nil }
                }
                .overlay {
                    if target == folderID {
                        RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }
}
#endif

// MARK: The Sources tab

/// The Sources tab: everything that brings videos, live TV, music, comics and books into the app, and every account
/// they sign in with, in one library. Subscriptions are cards that open on their own sources; cloud drives and
/// accounts are tiles that sign in where they sit; the switches that hide, order and remove sit at the end. Adding
/// any of it starts from the + (Add a Source), never from Settings.
struct SourcesLibraryView: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    /// Auto Update Subscriptions (`SubscriptionAutoUpdate`, #5736). @StoredSetting, not @AppStorage: the row is drawn in
    /// the ScrollViewReader's closure, which iOS 17 didn't redraw for this dotted key, so the switch looked stuck (#3926).
    @StoredSetting(Store.autoUpdateIntervalKey) private var autoUpdateInterval = SubscriptionAutoUpdate.current().rawValue
    /// The chip picked this visit. Not saved: the tab always opens on everything.
    @State private var filterKey = LibraryFilter.all.rawValue
    @State private var subscriptionDropTarget: String?
    @State private var folderDropTarget: String?
    #if !os(tvOS)
    @ScaledMetric(relativeTo: .subheadline) private var coverTextScale: CGFloat = 1
    /// A switch's size, measured once on the page: the room each subscription card keeps for its own.
    @State private var switchSize = SubscriptionSwitchSizeKey.defaultValue
    #endif
    @State private var accounts = CloudDriveAccounts()
    @State private var platformAccounts: [LibraryAccount] = []
    @State private var signingIn: CloudProvider?
    @State private var signingOut: CloudProvider?
    /// A drive's TV sign-in being shown, or signed out of (Original Quality, under the drives).
    @State private var tvSignIn: CloudDriveQRLogin.Drive?
    @State private var tvSigningOut: QuarkTV.Service?
    @State private var tvRevision = 0
    /// AList, WebDAV and media servers, browsed from their tiles beside the drives.
    @State private var servers: [AListServer] = []
    /// Drives pinned in this profile, in pin order (not the order of the subscriptions or the account list).
    @State private var drivePins: [String] = []
    /// The server being added (a blank one) or edited.
    @State private var editingServer: AListServer?
    @State private var removingServer: AListServer?
    /// Why a sign-out or a server removal in Cloud Drives failed, shown at the top of that section:
    /// these used to swallow the error and close as if they had worked.
    @State private var driveActionError: String?
    /// The music extensions, read again with the page (their library isn't observed) for the Music section's row.
    @State private var musicExtensions: [MusicExtension] = []
    #if !os(tvOS)
    /// Folders on this device (#2755), the one being removed, and what the system's picker is choosing: a folder to
    /// add, or a file to play.
    @State private var localFolders: [LocalFolder] = []
    @State private var removingFolder: LocalFolder?
    @State private var picks = false
    @State private var picksFolder = true
    @State private var localError: String?
    /// A source's name being looked for (#3668): the page then lists the sources that match, from every subscription.
    @State private var sourceQuery = ""
    #endif
    @State private var adding = false
    /// The page this is to `ImportConflictDialog` for a file dropped on the library (#10691).
    @State private var dropConflictPresenter = UUID()
    @State private var dropping = false
    @State private var hidingSources = false
    @State private var arrangingOrder = false
    /// Edit, by the overview's Library heading: which of its tiles show, and in what order (#9428).
    @State private var editingTiles = false
    /// How the Subscriptions section orders its cards (#7955); a display choice, never the merge order in the store.
    @StoredSetting(Self.subscriptionSortKey) private var subscriptionSort = SubscriptionDisplaySort.custom.rawValue
    static let subscriptionSortKey = "sources.subscriptionSort"
    /// A subscription whose every source was filed into the viewer's own groups stands its card down
    /// (#9935, #8368). Off unless turned on: grouped sources keep their subscription's card for management.
    @StoredSetting(Self.hideGroupedKey) private var hidesGrouped = false
    static let hideGroupedKey = "sources.hideGroupedSubscriptions"
    private var subscriptionOrder: SubscriptionDisplaySort {
        SubscriptionDisplaySort(rawValue: subscriptionSort) ?? .custom
    }
    /// Not saved: a filter forgotten from last time would look like lost subscriptions.
    @State private var subscriptionStatus = SubscriptionStatusFilter.all
    #if !os(tvOS)
    /// A subscription's name being looked for in the Subscriptions / Turned Off list (#11775). Not saved, like the status filter.
    @State private var subscriptionQuery = ""
    #endif
    /// Signed-out drives take room on the page without ever holding anything (#4010).
    @StoredSetting(Self.hideSignedOutKey) private var hidesSignedOut = false
    static let hideSignedOutKey = "cloud.hideSignedOut"
    /// The platform accounts (Bilibili, Douyin) take room on the overview for viewers who never sign in to
    /// them (#10986): folded away from the section's header, leaving the heading to bring them back.
    @StoredSetting(Self.hideAccountsKey) private var hidesAccounts = false
    static let hideAccountsKey = "sources.hideAccounts"
    @State private var removing: SubscriptionEntry?
    /// A directory's switched-off batch (#11775), waiting on the same Remove question as one entry.
    @State private var removingDirectoryBatch: SubscriptionEntry?
    #if !os(tvOS)
    /// The subscriptions chosen while the section is selecting, to turn on, off or remove together (#6827, #7048); nil
    /// when it isn't.
    @State private var chosenSubscriptions: Set<String>?
    @State private var confirmsRemovingChosen = false
    #endif
    /// A group of the viewer's own being renamed from its card (#3670).
    @State private var namingFolder: SourceFolderNaming?
    @State private var addingToFolder: SourceFolder?
    /// A page opened from a menu outside a stack that takes `openRoute`.
    @State private var pushed: Route?
    /// The subscription the Add a Source page just added, opened as that page closes (#9483).
    @State private var openAfterAdding: String?
    /// When each subscription was last used (watched from, or its sources' page or one of its sources opened), by its
    /// list's origin: the shelf shows the latest first. Read with the page, not on every change to the history.
    @State private var subscriptionUses: [String: Date] = [:]
    /// iPhone, iPad and Mac: the part of the library this page shows, pushed from the overview; nil for the overview.
    /// Each page is a page of its own, with its own state and the same sheets, alerts and pickers: pushed with
    /// `navigationDestination(item:)` instead, a page isn't on the stack's path, and a `RouteLink` on it (a drive's files,
    /// a live plugin) pushed underneath it.
    private let page: SourcesPage?

    init(page: SourcesPage? = nil) { self.page = page }

    private var filter: LibraryFilter {
        let chosen = LibraryFilter(rawValue: filterKey) ?? .all
        return filters.contains(chosen) ? chosen : .all
    }
    private func shows(_ kind: LibraryFilter) -> Bool { filter == .all || filter == kind }

    @ViewBuilder private var library: some View {
        #if os(tvOS)
        chipLibrary
        #else
        if let page { pageLibrary(page) } else { overview }
        #endif
    }

    /// The cards the app and the viewer make beside the subscriptions: Pinned, Recommended, Telegram and the viewer's own groups.
    private func libraryCollections(_ groups: [SourceGroup]) -> [SourceGroup] {
        // Recommended is a subscription's own sources when one brings them; then its card stands for that group.
        let ownsBuiltIns = store.subscriptions.contains { entry in SubscriptionFiling.bringsBuiltIns(entry, document: store.documents[entry.address]) }
        return groups.filter { group in
            switch group.kind {
            case .pinned, .telegram: !group.sites.isEmpty
            case .builtIn: !group.sites.isEmpty && !ownsBuiltIns
            // The viewer's own groups follow, below, empty ones too.
            // The viewer's drives and servers are each a tile of their own in Cloud Drives, not one card here.
            case .folder, .cloudFiles, .subscription, .hidden: false
            }
        } + store.sourceFolders.folders.map { folder in
            // A group the viewer made stays until deleted, like a tag: one with nothing in it yet is a card with none.
            groups.first { $0.folderID == folder.id } ?? SourceGroup(kind: .folder(folder.id), title: folder.name, sites: [])
        }
    }

    #if os(tvOS)
    /// Apple TV's library: every section on one page, under the hero and the chips that pick them. iPhone, iPad and Mac
    /// open on `overview` instead; Apple TV keeps this page, as alerts and sheets on pushed pages hang tvOS 27 (#272).
    @ViewBuilder private var chipLibrary: some View {
        let groups = store.sourceGroups(includeHidden: false)
        let collections = libraryCollections(groups)
        let sites = store.subscription.map { store.orderedSites($0) } ?? []
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: LibraryMetrics.sectionSpacing) {
                LibraryHero(sourceCount: sites.count, subscriptionCount: store.subscriptions.count, liveCount: store.allLiveSources.count,
                            drivesConnected: CloudProvider.shown(store).filter { $0.isSignedIn(accounts) }.count,
                            sites: sites,
                            importing: store.importing,
                            browse: { open { SitesView() } }, add: openAdd,
                            jump: { section in
                                filterKey = LibraryFilter.all.rawValue
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(60))
                                    withAnimation(.smooth(duration: 0.4)) { proxy.scrollTo("library." + section, anchor: .top) }
                                }
                            },
                            refresh: store.hasRefreshableSources ? { Task { await store.refreshSubscriptions() } } : nil)
                .id("library.top")
                // A failed add or refresh; a good one shows in the cards themselves.
                if let message = store.importError { StatusNotice(text: message) } else { RefreshFailuresNotice() }
                sections(groups: groups, collections: collections, sites: sites)
            }
            .pageContainer()
            .animation(.smooth(duration: 0.3), value: filterKey)
        }
        // Where the page is scrolled to: returning from Manage or a sheet reloads the page, and without this
        // the list rebuilt at the top (#3638). The filter is the identity of the list's content: switching it
        // (a chip, or Music Sources arriving on the Music section) rebuilds a different, often shorter list, so
        // the remembered offset must reset rather than blank the page (#6601).
        .modifier(KeepsScrollPosition(resetKey: filterKey))
        // Unclipped so cards' shadows and focus lifts aren't cut.
        .scrollClipDisabled()
        #if DEBUG
        // `-qaScrollTo drives|accounts|live|music|manga|novels|rss|manage` opens the library at that section for screenshots.
        .task {
            guard let target = UserDefaults.standard.string(forKey: "qaScrollTo") else { return }
            try? await Task.sleep(for: .seconds(1.5))
            proxy.scrollTo("library." + target, anchor: .top)
        }
        #endif
        // Another page sent the viewer to a section here (Music Settings' Music Sources row): show that section.
        .onChange(of: store.sourcesAnchor, initial: true) { _, anchor in
            guard let anchor else { return }
            store.sourcesAnchor = nil
            // Select the section's chip instead of scrolling to it. This page is often pushed fresh (Music Settings
            // dismisses, then opens Sources on the More stack); an id-based scrollTo runs before its lazy content has
            // laid out, and against KeepsScrollPosition's scrollPosition binding it scrolled everything out of view —
            // a blank Sources page (#6601). Picking the chip needs no scroll and lands on the section on every platform.
            if let kind = LibraryFilter(rawValue: anchor), filters.contains(kind) {
                filterKey = kind.rawValue
                return
            }
            filterKey = LibraryFilter.all.rawValue
        }
        // #6897 (#6601): changing the filter rebuilds the list far shorter (e.g. All -> Music). On iOS 17
        // KeepsScrollPosition is a no-op, so a freshly pushed Sources page can inherit the tab's old scroll
        // offset; past the end of the shorter content that shows a blank page. Bring the always-present top
        // anchor back into view on the next frame, after the filtered sections have laid out — no fixed timer.
        // iOS 18+ is handled by KeepsScrollPosition's resetKey below: calling proxy.scrollTo alongside its
        // scrollPosition binding is exactly what scrolled the page out of view in the first place, so skip it there.
        .onChange(of: filterKey) { _, _ in
            if #available(iOS 18, macOS 15, tvOS 18, *) { return }
            Task { @MainActor in
                proxy.scrollTo("library.top", anchor: .top)
            }
        }
        }
        .screenBackdrop()
        .tabTitle(L10n.text("Sources"))
    }

    /// The library's sections, under the chips that pick them.
    @ViewBuilder private func sections(groups: [SourceGroup], collections: [SourceGroup], sites: [Site]) -> some View {
        if filters.count > 2 { filterChips }
        if shows(.subscriptions) || filter == .off { subscriptionSection(groups: groups, collections: collections) }
        if shows(.drives) { driveSection }
        if shows(.accounts), !platformAccounts.isEmpty { accountSection }
        if shows(.live), hasLive { liveSection }
        if shows(.music), showsMusic { musicSection }
        if shows(.manga), hasManga { mangaSection }
        if shows(.novels), hasNovels { novelSection }
        if shows(.rss), hasFeeds { rssSection }
        // Manage holds mixed on/off actions; it belongs to everything or Subscriptions, not the switched-off view.
        if shows(.subscriptions), store.hasRefreshableSources || store.subscription != nil { manageSection(sites: sites) }
    }
    #endif

    var body: some View {
        library
        #if !os(tvOS)
        .safeAreaInset(edge: .bottom, spacing: 0) { if chosenSubscriptions != nil { subscriptionSelectionBar } }
        .animation(.smooth(duration: 0.25), value: chosenSubscriptions != nil)
        // Selecting ends with the subscriptions view: another chip, or no subscriptions left.
        .onChange(of: filterKey) { chosenSubscriptions = nil }
        .onChange(of: store.subscriptions.isEmpty) { _, empty in if empty { chosenSubscriptions = nil } }
        .toolbar {
            // The overview's and the Subscriptions page's: the other pages add from their own tiles.
            if page == nil || page == .subscriptions {
            #if os(macOS)
            if store.hasRefreshableSources {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await store.refreshSubscriptions() } } label: {
                        Label(L10n.text("Refresh All"), systemImage: "arrow.clockwise")
                    }
                    .disabled(store.importing)
                    .help(L10n.text("Refresh All"))
                    .accessibilityIdentifier("sources.refreshAll")
                }
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Button(action: openAdd) { Label(L10n.text("Add a Source"), systemImage: "plus") }
                    .accessibilityIdentifier("sources.add")
                    #if os(macOS)
                    .help(L10n.text("Add a Source"))
                    #endif
            }
            }
        }
        .sheet(isPresented: $adding, onDismiss: { reload(); openAdded() }) { AddSourceSheet { openAfterAdding = $0 } }
        // A source file dropped on the library is added as Add from File adds it (#10691): the same import,
        // with its question about a clashing name, instead of opening the sheet and picking the file again.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(SubscriptionFile.handles)
            guard !files.isEmpty, !store.importing else { return false }
            store.importConflicts.start(dropConflictPresenter) {
                _ = await store.importSubscriptionFiles(files, presenter: dropConflictPresenter)
                reload()
            }
            return true
        } isTargeted: { over in
            withAnimation(.smooth(duration: 0.2)) { dropping = over }
        }
        .overlay {
            // The page says it takes the file before it is let go.
            if dropping {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6).allowsHitTesting(false).transition(.opacity)
            }
        }
        .importConflictDialog(presenter: dropConflictPresenter)
        #endif
        .sheet(isPresented: $hidingSources) { HiddenSourcesEditor() }
        .sheet(isPresented: $arrangingOrder) {
            if let config = store.subscription {
                // Only the sources the search actually asks, as the Sources page's editor does (#11941).
                SourceOrderEditor(sites: store.orderedSites(config).filter { store.searchSources.includes($0, origin: config.origin) },
                                  automatic: store.automaticSites(config).filter { store.searchSources.includes($0, origin: config.origin) })
            }
        }
        .cloudSignIn($signingIn, done: reload)
        .driveTVSignIn($tvSignIn) { tvRevision += 1 }
        .filesModal(item: $editingServer) { AListServerForm(server: $0, saved: reload) }
        #if !os(tvOS)
        // The system's picker, in place: the folder or file is read where it is, never copied.
        .fileImporter(isPresented: $picks, allowedContentTypes: picksFolder ? [.folder] : [.audiovisualContent, .data]) { result in
            switch result {
            // By what was picked, not what was asked for: this page can start afresh under the picker, and a file taken
            // for a folder was kept as one that never opened.
            case .success(let url) where LocalFolders.isFolder(url):
                do { try LocalFolders.add(url); localError = nil } catch {
                    Diagnostics.shared.failure("files", "add local folder", error)
                    localError = error.localizedDescription
                }
                reload()
            case .success(let url): store.playLocalFile(url)
            case .failure(let failure): localError = failure.localizedDescription
            }
        }
        #endif
        .alert(L10n.text("Remove “%@”", removing?.title ?? ""),
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { entry in
            Button(L10n.text("Remove"), role: .destructive) { store.removeSubscription(entry) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        .alert(L10n.text("Remove %lld Subscriptions",
                         removingDirectoryBatch?.switchedOffFromSameDirectory(in: store.subscriptions).count ?? 0),
               isPresented: Binding(get: { removingDirectoryBatch != nil },
                                    set: { if !$0 { removingDirectoryBatch = nil } }),
               presenting: removingDirectoryBatch) { entry in
            Button(L10n.text("Remove"), role: .destructive) {
                store.removeSubscriptions(Set(entry.switchedOffFromSameDirectory(in: store.subscriptions).map(\.address)))
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        .sourceFolderNaming($namingFolder)
        #if !os(tvOS)
        .sheet(item: $addingToFolder) { SourceFolderPicker(folder: $0) }
        #endif
        .navigationDestination(item: $pushed) { $0.build().environment(\.swapRoute, nil) }
        .onAppear(perform: reload)
        .onChange(of: store.section) { _, section in if section == .sites { reload() } }
        #if DEBUG
        // `-qaAddSource 1` opens Add a Source for screenshots; `-qaSourcesFilter <kind>` picks a chip.
        .task {
            // The overview's alone: a page pushed from it doesn't run them again.
            guard page == nil else { return }
            let defaults = UserDefaults.standard
            #if os(tvOS)
            if let kind = defaults.string(forKey: "qaSourcesFilter") { filterKey = kind }
            #else
            // `-qaSourcesFind <text>` looks for sources by that name (#3668).
            if let text = defaults.string(forKey: "qaSourcesFind") { sourceQuery = text }
            #endif
            // `-qaSourceGroup '<name>=<source key>,<source key>'` files those sources in a group of that name (#3670);
            // several groups are separated by `;`, and `<name>=` alone makes an empty one.
            if let specs = defaults.string(forKey: "qaSourceGroup") {
                for spec in specs.split(separator: ";") { await qaSourceGroup(String(spec)) }
            }
            // `-qaNewGroup 1` opens New Group, as its row in Manage does (`-qaNewGroupName` types a name in it).
            if defaults.bool(forKey: "qaNewGroup") {
                try? await Task.sleep(for: .seconds(1))
                namingFolder = .new(nil)
            }
            // `-qaCheckSources 1` opens Check Sources, which starts a check (#3626).
            if defaults.bool(forKey: "qaCheckSources") {
                try? await Task.sleep(for: .seconds(1))
                open { SourceCheckView() }
            }
            // `-qaBrowseSources 1` opens the sources list with its health summary; `check` also checks every source;
            // `only:<title>` opens one subscription's or group's sources, as its card does.
            if let browse = defaults.string(forKey: "qaBrowseSources") {
                try? await Task.sleep(for: .seconds(1))
                if browse.hasPrefix("only:") {
                    let title = String(browse.dropFirst(5))
                    for _ in 0..<120 where !store.sourceGroups(includeHidden: false).contains(where: { $0.title == title }) {
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    if let group = store.sourceGroups(includeHidden: false).first(where: { $0.title == title }) {
                        open { SitesView(only: group.id) }
                    }
                    return
                }
                if browse == "check" {
                    // A QA subscription is still importing at launch: wait for its sources.
                    for _ in 0..<120 where store.sourceGroups(includeHidden: false).isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
                    store.checkSources()
                }
                open { SitesView() }
            }
            // `-qaOpenDrive quark` opens a signed-in drive's files, as its tile does.
            if let key = defaults.string(forKey: "qaOpenDrive"), let drive = CloudFiles.drive(key: key) {
                try? await Task.sleep(for: .seconds(1))
                pushed = Route { AnyView(CloudFolderView(drive: drive, folder: drive.root, name: drive.name)) }
            }
            guard defaults.bool(forKey: "qaAddSource") || defaults.bool(forKey: "qaAddSubscription") else { return }
            try? await Task.sleep(for: .seconds(1))
            openAdd()
        }
        #endif
    }

    #if !os(tvOS)
    // MARK: Overview

    /// Where iPhone, iPad and Mac open: the find field, a header card with the count and the library's health, a shelf of
    /// the first subscriptions, and a tile for each other part of the library that opens it on a page of its own.
    /// Whatever the viewer has, it is this much: the whole library on one page built every card, tile and grid of every
    /// section up front, and redrew all of it when any part changed, which stalled the page with many subscriptions
    /// (#8050, #7916). Nothing here moves while the page is idle.
    @ViewBuilder private var overview: some View {
        let sites = store.subscription.map { store.orderedSites($0) } ?? []
        let needle = sourceQuery.trimmingCharacters(in: .whitespaces)
        libraryScroll(refreshes: true) {
            VStack(alignment: .leading, spacing: OverviewMetrics.gap) {
                if !sites.isEmpty { SourceFilterField(query: $sourceQuery).accessibilityIdentifier("sources.find") }
                if !sites.isEmpty, !needle.isEmpty {
                    SourceSearchMatches(query: needle)
                } else {
                    OverviewHeader(sites: sites, subscriptionCount: store.subscriptions.count, importing: store.importing,
                                   browse: { open { SitesView() } },
                                   refresh: store.hasRefreshableSources ? { Task { await store.refreshSubscriptions() } } : nil,
                                   add: openAdd)
                    // A failed add or refresh; a good one shows on the cards themselves.
                    if let message = store.importError { StatusNotice(text: message).transition(ContinuousMotion.panelTransition) } else { RefreshFailuresNotice() }
                    overviewSubscriptions.padding(.top, OverviewMetrics.sectionGap)
                    overviewLibrary(sourceCount: sites.count).padding(.top, OverviewMetrics.sectionGap)
                }
            }
            // The notice makes room for itself.
            .animation(ContinuousMotion.settle, value: store.importError)
            // One column on a wide iPad or Mac window: the tiles stop at four across rather than stretching.
            .frame(maxWidth: OverviewMetrics.width, alignment: .leading)
            .frame(maxWidth: .infinity)
            .environment(\.overviewRoomy, overviewRoomy)
        }
        #if os(macOS)
        // The library gives way to what the find field finds, and comes back.
        .macCrossfade(needle.isEmpty)
        #endif
        .tabTitle(L10n.text("Sources"))
        .modifier(ClipboardSubscriptions())
        // Another page sent the viewer to a part of the library (Music Settings' Music Sources row): open its page.
        .onChange(of: store.sourcesAnchor, initial: true) { _, anchor in
            guard let anchor else { return }
            store.sourcesAnchor = nil
            sourceQuery = ""
            guard let page = SourcesPage(rawValue: anchor), shownPages.contains(page) else { return }
            // On the next turn: this page is often on its way in itself (Music Settings opens Sources, then its Music page).
            Task { @MainActor in openPage(page) }
        }
        #if DEBUG
        // `-qaSourcesFilter <kind>` and `-qaScrollTo <kind>` (subscriptions, off, drives, local, accounts, live, music, manga,
        // novels, rss, manage) open that part's page for screenshots.
        .task {
            let defaults = UserDefaults.standard
            guard let kind = defaults.string(forKey: "qaSourcesFilter") ?? defaults.string(forKey: "qaScrollTo"),
                  let page = SourcesPage(rawValue: kind) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            openPage(page)
        }
        #endif
    }

    /// An iPad's full width or a Mac window: larger covers and tiles, three or four across.
    private var overviewRoomy: Bool {
        #if os(iOS)
        sizeClass == .regular
        #else
        true
        #endif
    }

    /// A part of the library on a page of its own: today's section, without the header its navigation title replaces.
    @ViewBuilder private func pageLibrary(_ page: SourcesPage) -> some View {
        libraryScroll(refreshes: page == .subscriptions || page == .off) {
            switch page {
            case .subscriptions, .off:
                RefreshFailuresNotice()
                let groups = store.sourceGroups(includeHidden: false)
                subscriptionSection(groups: groups, collections: libraryCollections(groups))
            case .drives: driveSection
            case .local: localSection
            case .accounts: accountSection
            case .live: liveSection
            case .music: musicSection
            case .manga: mangaSection
            case .novels: novelSection
            case .rss: rssSection
            // A page of its own (`libraryPage`).
            case .layouts: EmptyView()
            case .manage: manageSection(sites: store.subscription.map { store.orderedSites($0) } ?? [])
            }
        }
        .environment(\.librarySectionOwnsPage, true)
        .screenTitle(page.title)
    }

    /// The overview's and its pages' scroll view.
    @ViewBuilder private func libraryScroll<Content: View>(refreshes: Bool, @ViewBuilder content: () -> Content) -> some View {
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: LibraryMetrics.sectionSpacing) { content() }
                #if os(macOS)
                // The iPad's width: a wide window gets margins, not wider banners and longer rows of tiles.
                .frame(maxWidth: 1000)
                #endif
                .pageContainer()
                #if os(iOS)
                // Scrolled to the end, the last row could stay half under the tab bar (#4410).
                .tabBarClearance()
                #endif
        }
        .scrollDismissesKeyboard(.interactively)
        // Where the page is scrolled to: returning from a page or a sheet reloads it, and without this the list rebuilt
        // at the top (#3638).
        .modifier(KeepsScrollPosition())
        #if os(iOS)
        // Unclipped so cards' shadows aren't cut. Refresh All by pulling, where the subscriptions show.
        if refreshes {
            scroll.scrollClipDisabled().refreshable { if store.hasRefreshableSources { await store.refreshSubscriptions() } }
                .screenBackdrop()
        } else {
            scroll.scrollClipDisabled().screenBackdrop()
        }
        #else
        // The page has no toolbar band, and the window's soft scroll edge doesn't reach this scroll view: without a stop,
        // cards scroll on under the title and the +. They fade out over a few points under the toolbar instead.
        scroll
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                    Rectangle()
                }
            }
            .screenBackdrop()
        #endif
    }

    /// The pages the overview has a row for, in its order; a part with nothing in it has none, as it had no section.
    private var shownPages: [SourcesPage] {
        var pages: [SourcesPage] = [.subscriptions, .drives, .local]
        // The subscriptions the viewer switched off, gathered to turn back on (#6443), after the drives rather
        // than beside Subscriptions as if it were a kind of its own (#6871), as the filter chips already order it.
        if store.subscriptions.contains(where: { !$0.enabled }) { pages.append(.off) }
        if !platformAccounts.isEmpty { pages.append(.accounts) }
        if hasLive { pages.append(.live) }
        if showsMusic { pages.append(.music) }
        if hasManga { pages.append(.manga) }
        if hasNovels { pages.append(.novels) }
        if hasFeeds { pages.append(.rss) }
        #if os(iOS)
        pages.append(.layouts)
        #endif
        if store.hasRefreshableSources || store.subscription != nil { pages.append(.manage) }
        return pages
    }

    private func openPage(_ page: SourcesPage) {
        open { Self.libraryPage(page) }
    }

    @ViewBuilder private static func libraryPage(_ page: SourcesPage) -> some View {
        #if os(iOS)
        if page == .layouts { PlayerLayoutsView() } else { SourcesLibraryView(page: page) }
        #else
        SourcesLibraryView(page: page)
        #endif
    }

    /// How many subscriptions the shelf shows before See All: the most recently used.
    private static let shelfCount = 8

    /// Leaves out the subscriptions switched off and those whose sources are all hidden (#8963, #10087):
    /// hiding a subscription, or turning it off, must not leave its card on the Recent shelf. When that is
    /// every one, the shelf shows no cards; See All still lists them all for managing.
    private func unhidden(_ subscriptions: [SubscriptionEntry], groups: [SourceGroup]) -> [SubscriptionEntry] {
        SubscriptionSourceVisibility.recentShelf(subscriptions, origin: { store.documents[$0.address]?.origin }, groups: groups)
    }

    /// The subscriptions on the shelf: the most recently used first, then the ones never used in their own order.
    private func shelfSubscriptions(_ subscriptions: [SubscriptionEntry]) -> [SubscriptionEntry] {
        guard !subscriptionUses.isEmpty else { return Array(subscriptions.prefix(Self.shelfCount)) }
        let used = subscriptions.enumerated().map { index, entry in
            (index, entry, store.documents[entry.address].flatMap { subscriptionUses[$0.origin.absoluteString] } ?? subscriptionUses[entry.address])
        }
        return used.sorted { a, b in
            switch (a.2, b.2) {
            case let (x?, y?): x == y ? a.0 < b.0 : x > y
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.0 < b.0
            }
        }
        .prefix(Self.shelfCount).map(\.1)
    }

    /// The first subscriptions as cover cards on a shelf that scrolls sideways (lazily), under a header with See All and,
    /// while some are off, the way to them.
    @ViewBuilder private var overviewSubscriptions: some View {
        let subscriptions = store.subscriptions
        let off = subscriptions.filter { !$0.enabled }.count
        if subscriptions.isEmpty {
            // The header card invites the first add. Groups of the viewer's own or pinned sources still lead to their cards.
            if !libraryCollections(store.sourceGroups(includeHidden: false)).isEmpty {
                shelfHeader(off: 0, seeAll: L10n.text("See All"))
            }
        } else {
            let groups = store.sourceGroups(includeHidden: false)
            // Hide Grouped Subscriptions (#9935) stands a filed subscription's card down in the list;
            // the shelf kept it, so it was still outside its group here (#11367). One with a problem
            // keeps its card, as in the list, or its way back to managing it would be gone.
            let away = hidesGrouped ? store.filedAway(subscriptions, groups: groups) : []
            let shown = away.isEmpty ? subscriptions
                : subscriptions.filter { !away.contains($0.address) || store.subscriptionErrors[$0.address] != nil }
            let shelf = shelfSubscriptions(unhidden(shown, groups: groups))
            let size = OverviewMetrics.cover(roomy: overviewRoomy, textScale: coverTextScale)
            VStack(alignment: .leading, spacing: 12) {
                shelfHeader(off: off, seeAll: L10n.text("See All (%lld)", subscriptions.count))
                if !shelf.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: OverviewMetrics.shelfSpacing) {
                            ForEach(shelf, id: \.address) { entry in
                                shelfCard(entry, size: size, card: SubscriptionFiling.card(for: entry, document: store.documents[entry.address], groups: groups))
                            }
                        }
                        // Room for a pressed card's shadow and scale.
                        .padding(.vertical, 6)
                    }
                    // The shelf runs on past the page's margin, as a shelf in Music does.
                    .scrollClipDisabled()
                    .frame(height: size.height + 12)
                    .padding(.vertical, -6)
                }
            }
        }
    }

    private func shelfHeader(off: Int, seeAll: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            // The shelf goes by what was used last, not by the order set in See All (#8627).
            Text(L10n.text(store.subscriptions.isEmpty ? "Subscriptions" : "Recent Subscriptions")).font(OverviewMetrics.heading).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if off > 0 {
                // The subscriptions the viewer switched off, gathered to turn back on (#6443).
                RouteLink { SourcesLibraryView(page: .off) } label: {
                    HStack(spacing: 4) {
                        Text(L10n.text("Turned Off"))
                        Text(off.formatted()).monospacedDigit()
                    }
                }
                .buttonStyle(.plain)
                .font(LibraryFont.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("sources.row.off")
            }
            RouteLink { SourcesLibraryView(page: .subscriptions) } label: {
                HStack(spacing: 3) {
                    Text(seeAll)
                    Image(systemName: "chevron.right").font(LibraryFont.caption.weight(.bold))
                }
            }
            .buttonStyle(.plain)
            .font(LibraryFont.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("sources.subscriptions.seeAll")
        }
    }

    /// A subscription's cover: it opens as its card does, and its menu is the card's (Turn On or Off among it).
    private func shelfCard(_ entry: SubscriptionEntry, size: CGSize, card opening: (opens: SourceGroup, sites: [Site])?) -> some View {
        RouteLink { Self.destination(entry, card: opening) } label: {
            SubscriptionCover(entry: entry, sites: opening?.sites ?? [], size: size)
        }
        .buttonStyle(OverviewPressStyle())
        // Built when the menu opens, as the card's (#7701).
        .contextMenu { DeferredMenuItems { subscriptionMenu(entry) } }
        .accessibilityIdentifier("sources.subscription." + entry.title)
    }

    /// Every other part of the library as a tile, two to four across, with Manage as a quiet row under them. In the
    /// viewer's order, without the tiles they hid (#9428); until they edit it, all of them as they come. A hidden tile's
    /// page still opens from everywhere else that leads to it.
    private func overviewLibrary(sourceCount: Int) -> some View {
        let there = shownPages.filter { $0 != .subscriptions && $0 != .off && $0 != .manage }.map(LibraryTileKind.page)
        let kinds = LibraryTileKind.arranged(store.tabLayout).filter { $0 == .all ? sourceCount > 0 : there.contains($0) }
        let columns = [GridItem(.adaptive(minimum: OverviewMetrics.tileMin(roomy: overviewRoomy)), spacing: OverviewMetrics.tileSpacing)]
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(L10n.text("Library")).font(OverviewMetrics.heading).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(L10n.text("Edit")) { editingTiles = true }
                    .buttonStyle(.plain)
                    .font(LibraryFont.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("sources.library.edit")
            }
            LazyVGrid(columns: columns, spacing: OverviewMetrics.tileSpacing) {
                ForEach(kinds.filter { !$0.isHidden(store.tabLayout) }) { kind in
                    switch kind {
                    case .all:
                        RouteLink { SitesView() } label: {
                            LibraryTile(symbol: "k-grid-indigo", tint: SourcesPage.allSourcesTint, title: kind.title,
                                        value: L10n.text("%lld sources", sourceCount))
                        }
                        .buttonStyle(OverviewPressStyle())
                        .accessibilityIdentifier("sources.row.all")
                    case .page(let page):
                        RouteLink { Self.libraryPage(page) } label: {
                            LibraryTile(symbol: page.icon, tint: page.tint, title: kind.title, value: summary(page))
                        }
                        .buttonStyle(OverviewPressStyle())
                        .accessibilityIdentifier("sources.row." + page.rawValue)
                    }
                }
            }
            if shownPages.contains(.manage) {
                RouteLink { SourcesLibraryView(page: .manage) } label: {
                    OverviewRow(symbol: SourcesPage.manage.icon, title: SourcesPage.manage.title)
                        .background { LibrarySurface(tint: .clear, focused: false, radius: OverviewMetrics.tileRadius) }
                        .growsIntoPage(cornerRadius: OverviewMetrics.tileRadius)
                }
                .buttonStyle(OverviewPressStyle())
                .accessibilityIdentifier("sources.row.manage")
                .padding(.top, 4)
            }
        }
        .sheet(isPresented: $editingTiles) { LibraryTilesEditor(there: kinds.map(\.id)) }
    }

    /// A row's count: what the section's header counted.
    private func summary(_ page: SourcesPage) -> String? {
        func count(_ value: Int) -> String? { value > 0 ? value.formatted() : nil }
        switch page {
        case .drives:
            let connected = CloudProvider.shown(store).filter { $0.isSignedIn(accounts) }.count
            return connected > 0 ? L10n.text("%lld connected", connected) : nil
        case .accounts:
            let signedIn = platformAccounts.filter(\.signedIn).count
            return signedIn > 0 ? L10n.text("%lld signed in", signedIn) : nil
        case .live:
            let live = store.allLiveSources.count
            return live > 0 ? L10n.text("%lld live playlists", live) : nil
        case .music:
            return count(musicSourceCount)
        case .manga: return count(MangaStore.shared.repositories.isEmpty ? MangaStore.shared.sources.count : MangaStore.shared.repositories.count)
        case .novels: return count(NovelStore.shared.enabledKeys.count)
        case .rss: return count(FeedStore.shared.feeds.count)
        case .layouts: return PlayerLayoutLibrary.shared.items.first { $0.id == PlayerLayoutLibrary.shared.chosen }?.name ?? L10n.text("Standard")
        case .subscriptions, .off, .local, .manage: return nil
        }
    }
    #endif

    // MARK: Filters

    /// The kinds this library has, in the chips' order; a kind with nothing in it has no chip.
    private var filters: [LibraryFilter] {
        var kinds: [LibraryFilter] = [.all, .subscriptions, .drives]
        // A chip for the subscriptions the viewer switched off, so they can be gathered and turned back on (#6443).
        if store.subscriptions.contains(where: { !$0.enabled }) { kinds.append(.off) }
        if !platformAccounts.isEmpty { kinds.append(.accounts) }
        if hasLive { kinds.append(.live) }
        if showsMusic { kinds.append(.music) }
        if hasManga { kinds.append(.manga) }
        if hasNovels { kinds.append(.novels) }
        if hasFeeds { kinds.append(.rss) }
        return kinds
    }
    /// Music's sources show while Music does, or while LX Music sources are added (they came with a subscription).
    private var showsMusic: Bool { !store.hiddenSections.contains(.music) || !store.lxSources.isEmpty }
    private var hasLive: Bool { store.extrasUnlocked || !store.livePlugins.isEmpty || !store.allLiveSources.isEmpty }
    /// A comic source added by address or file has no source list behind it (#8342): the section, its page
    /// and its chip keyed on lists alone, so Comic Sources vanished once one such source was installed.
    private var hasManga: Bool { !MangaStore.shared.repositories.isEmpty || !MangaStore.shared.sources.isEmpty }
    private var hasNovels: Bool { !NovelStore.shared.lists.isEmpty || !NovelStore.shared.offers.isEmpty }
    /// RSS shows with its first feed, added with Add a Source like any other subscription (#6035).
    private var hasFeeds: Bool { !FeedStore.shared.feeds.isEmpty }

    #if os(tvOS)
    private var filterChips: some View {
        // Keep the selected chip in view: arriving here with a filter already chosen (Music settings › Music
        // Sources lands on the music filter, seventh in the row) otherwise shows a filtered list with no
        // visible selected chip on a phone (#6976).
        ChipRow(scrollTo: filter.rawValue) {
            HStack(spacing: LibraryMetrics.chipSpacing) {
                ForEach(filters) { kind in
                    Chip(title: kind.title, selected: kind == filter, symbol: kind.symbol) {
                        withAnimation(.smooth(duration: 0.3)) { filterKey = kind.rawValue }
                    }
                    .id(kind.rawValue)
                    .accessibilityIdentifier("sources.filter." + kind.rawValue)
                }
            }
            // Room inside the row's clip for the glass rims and shadows above and below, given back outside.
            .padding(.vertical, 8)
        }
        .padding(.vertical, -8)
        .tvFocusSection()
    }
    #endif

    // MARK: Subscriptions

    @ViewBuilder
    private func subscriptionSection(groups: [SourceGroup], collections: [SourceGroup]) -> some View {
        // The switched-off view gathers the subscriptions the viewer turned off, regardless of their own groups (#6443).
        let off = filter == .off || page == .off
        let all = off ? store.subscriptions.filter { !$0.enabled } : store.subscriptions
        // The status filter (#6467) narrows what shows; selecting then acts on the shown subscriptions.
        let byStatus = off ? all : all.filter { subscriptionStatus.keeps($0, hasError: store.subscriptionErrors[$0.address] != nil) }
        #if os(tvOS)
        let subscriptions = byStatus
        let searching = false
        #else
        // The find field narrows the same way, so Select All in a search turns on, off or removes only what matched (#11775).
        let subscriptions = byStatus.filter { SubscriptionSearch.matches($0, query: subscriptionQuery) }
        let searching = !subscriptionQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        #endif
        // Only the display order changes (#7955): `store.subscriptions` itself stays in its merge order.
        // Hiding grouped subscriptions (#9935) is display only too, and never while selecting, under a status or in the
        // turned-off view, where every card is the way back to managing that subscription. One with a problem keeps its card.
        // A search reaches a filed-away subscription too: hiding grouped ones must not hide the one being looked for.
        let away = hidesGrouped && !off && !selecting && !searching && subscriptionStatus == .all ? store.filedAway(subscriptions, groups: groups) : []
        let visible = away.isEmpty ? subscriptions
            : subscriptions.filter { !away.contains($0.address) || store.subscriptionErrors[$0.address] != nil }
        let shown = subscriptionOrder.sorted(visible, hasError: { store.subscriptionErrors[$0.address] != nil })
        // Selecting, the header has Select All and Done in place of Refresh All and Add.
        LibrarySection(id: "subscriptions", title: off ? L10n.text("Turned Off") : L10n.text("Subscriptions"),
                       count: visible.count, refresh: refreshAllAction, refreshDisabled: store.importing, action: addAction,
                       headerButtons: selectButtons(subscriptions), headerMenu: selecting ? nil : AnyView(subscriptionSortControl)) {
            #if !os(tvOS)
            // A directory can leave hundreds here (#11775); a list that fits on a screen needs no field.
            // It stays while it holds a search, or removing matches could leave the list narrowed with no field to clear.
            if all.count > 12 || searching {
                SourceFilterField(query: $subscriptionQuery, placeholder: L10n.text("Find a subscription"))
                    .accessibilityIdentifier("sources.subscriptions.find")
            }
            #endif
            if subscriptions.isEmpty, !all.isEmpty {
                Text(L10n.text("No Matching Subscriptions"))
                    .font(LibraryFont.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                subscriptionContent(off: off, subscriptions: shown, groups: groups, collections: searching ? [] : collections)
            }
        }
    }

    @ViewBuilder
    private func subscriptionContent(off: Bool, subscriptions: [SubscriptionEntry], groups: [SourceGroup], collections: [SourceGroup]) -> some View {
        if store.subscriptions.isEmpty && collections.isEmpty {
            LibraryEmptyCard(symbol: "k-rss-indigo",
                             title: L10n.text("No Subscriptions Yet"),
                             message: L10n.text("Paste the address of a TVBox subscription or an M3U playlist, or pick a file."),
                             action: L10n.text("Add a Source"), perform: openAdd)
        } else {
            // Selecting lists subscriptions alone: the cards the app makes itself aren't ones to turn off or remove.
            // Every subscription keeps its card unless hiding grouped ones is on (#9935): a source in one of
            // the viewer's groups otherwise stays in its subscription too.
            let items = (!off && !selecting && subscriptionStatus == .all ? collections.map(SubscriptionsItem.collection) : [])
                + subscriptions.map(SubscriptionsItem.subscription)
            LibraryLazyGrid(items: items, minimum: LibraryMetrics.cardMin, kind: subscriptionsKind) { item in
                switch item {
                case .collection(let group):
                    RouteLink { SitesView(only: group.id) } label: { CollectionCard(group: group, count: store.sourceCount(in: group)) }
                        .tileButton()
                        .contextMenu {
                            if let folder = group.folderID.flatMap(store.sourceFolders.folder(id:)) {
                                SourceFolderActions(folder: folder, add: { addingToFolder = $0 }) { namingFolder = .rename($0) }
                                // The same switch as in the sort menu, where the grouped subscription still
                                // showing outside its group is seen (#11625, #11367).
                                Toggle(L10n.text("Hide Grouped Subscriptions"), menuIcon: "eye.slash", isOn: $hidesGrouped)
                            }
                            // A channel is removed from its own subscription, whose card sits far down the
                            // list; the Telegram card is where the channel shows, so its menu offers each
                            // channel's subscription here too (#6652).
                            if group.kind == .telegram {
                                ForEach(group.sites) { site in
                                    if let entry = SubscriptionFiling.entry(for: site, entries: store.subscriptions, documents: store.documents) {
                                        Menu(entry.title, menuIcon: "paperplane") { subscriptionMenu(entry) }
                                    }
                                }
                            }
                        }
                        #if !os(tvOS)
                        .modifier(FolderDropTarget(folderID: group.folderID, target: $folderDropTarget) { dragged in
                            guard let folderID = group.folderID else { return false }
                            return store.moveSubscription(dragged, toFolder: folderID)
                        })
                        #endif
                        .accessibilityIdentifier("sources.collection." + SourceLists.accessibilityID(group.id))
                case .subscription(let entry):
                    // A Telegram channel's card opens the group its channel is in (#4559).
                    subscriptionCard(entry, card: SubscriptionFiling.card(for: entry, document: store.documents[entry.address], groups: groups))
                }
            }
            #if !os(tvOS)
            // Sorted, moved, added or removed, a card goes to its new place.
            .animation(ContinuousMotion.rows, value: items.map(\.id))
            .modifier(SwitchRoom(size: $switchSize))
            #endif
        }
    }

    /// Cards that lay out alike, for the grid's guess at the height of the ones it hasn't built: whether the counts show,
    /// whether a problem takes the status line (with the time under it), whether the list is loaded and whether
    /// a file badge sits under the symbol.
    private func subscriptionsKind(_ item: SubscriptionsItem) -> Int {
        guard case .subscription(let entry) = item else { return 0 }
        let copy = store.documents[entry.address]
        let counts = copy.map { !$0.sites.isEmpty || !$0.lives.isEmpty } ?? false
        let problem = store.subscriptionErrors[entry.address] != nil || !entry.enabled
        return 1 + (counts ? 1 : 0) + (problem ? 2 : 0) + (copy == nil ? 4 : 0) + (entry.fileFormat != nil ? 8 : 0)
    }

    @ViewBuilder
    private func subscriptionCard(_ entry: SubscriptionEntry, card opening: (opens: SourceGroup, sites: [Site])?) -> some View {
        #if os(tvOS)
        linkedCard(entry, card: opening)
        #else
        if let chosen = chosenSubscriptions {
            let selected = chosen.contains(entry.address)
            Button {
                if selected { chosenSubscriptions?.remove(entry.address) } else { chosenSubscriptions?.insert(entry.address) }
            } label: { SubscriptionCard(entry: entry, sites: opening?.sites ?? [], selection: selected) }
                .tileButton()
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("sources.subscription.select." + entry.title)
        } else {
            linkedCard(entry, card: opening)
                // The switch on the card itself (#5483): one tap, and whether a subscription is on shows at a glance.
                // Over the card rather than in it, where the card's own button would take the tap.
                .overlay(alignment: .trailing) {
                    SubscriptionSwitch(entry: entry, disabled: store.importing).equatable()
                        .padding(.trailing, LibraryMetrics.padding)
                }
                #if os(iOS)
                // A swipe to the left turns it on or off too (#4549).
                .background { SubscriptionSwipe(entry: entry).equatable() }
                #endif
        }
        #endif
    }

    private var refreshAllAction: (() -> Void)? {
        if !store.hasRefreshableSources || selecting { return nil }
        return { Task { await store.refreshSubscriptions() } }
    }

    /// The Subscriptions section's display sort (#7955): a menu of Custom Order, Name, Status and Import Time, changing
    /// only what the list shows, with hiding grouped subscriptions (#9935) under it on every platform.
    @ViewBuilder private var subscriptionSortControl: some View {
        #if os(tvOS)
        Menu {
            Picker(L10n.text("Sort By"), selection: $subscriptionSort) {
                ForEach(SubscriptionDisplaySort.allCases) { order in
                    Text(order.title).tag(order.rawValue)
                }
            }
            .pickerStyle(.inline)
            Toggle(L10n.text("Hide Grouped Subscriptions"), menuIcon: "eye.slash", isOn: $hidesGrouped)
        } label: {
            Label(subscriptionOrder.title, systemImage: "arrow.up.arrow.down")
                .font(LibraryFont.subheadline.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L10n.text("Sort By"))
        .accessibilityValue(subscriptionOrder.title)
        .accessibilityIdentifier("sources.subscriptions.sort")
        #else
        Menu {
            Picker(L10n.text("Sort By"), selection: $subscriptionSort) {
                ForEach(SubscriptionDisplaySort.allCases) { order in
                    Text(order.title).tag(order.rawValue)
                }
            }
            .pickerStyle(.inline)
            Picker(L10n.text("Show"), selection: $subscriptionStatus.animation(ContinuousMotion.rows)) {
                ForEach(SubscriptionStatusFilter.allCases) { status in
                    Text(status.title).tag(status)
                }
            }
            .pickerStyle(.inline)
            Toggle(L10n.text("Hide Grouped Subscriptions"), menuIcon: "eye.slash", isOn: $hidesGrouped.animation(ContinuousMotion.rows))
        } label: {
            Label(L10n.text("Sort By"), systemImage: subscriptionStatus == .all ? "arrow.up.arrow.down" : "line.3.horizontal.decrease")
                .labelStyle(.iconOnly)
                .font(LibraryFont.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .fixedSize()
        .help(L10n.text("Sort By"))
        .accessibilityLabel(L10n.text("Sort By"))
        .accessibilityValue(subscriptionOrder.title)
        .accessibilityIdentifier("sources.subscriptions.sort")
        #endif
    }

    private var addAction: (String, () -> Void)? {
        if selecting { return nil }
        return (L10n.text("Add"), { openAdd() })
    }

    #if !os(tvOS)
    private var selecting: Bool { chosenSubscriptions != nil }

    /// Select at the end of the section's header; while selecting, Select All (or Deselect All) and Done.
    private func selectButtons(_ shown: [SubscriptionEntry]) -> [LibraryHeaderButton] {
        guard !shown.isEmpty else { return [] }
        guard let chosen = chosenSubscriptions else {
            return [.init(title: L10n.text("Select"), id: "sources.subscriptions.select") { withAnimation(.smooth(duration: 0.25)) { chosenSubscriptions = [] } }]
        }
        let all = Set(shown.map(\.address))
        let everything = !all.isEmpty && chosen.isSuperset(of: all)
        return [.init(title: L10n.text(everything ? "Deselect All" : "Select All"), id: "sources.subscriptions.selectAll") { chosenSubscriptions = everything ? [] : all },
                .init(title: L10n.text("Done"), id: "sources.subscriptions.done") { withAnimation(.smooth(duration: 0.25)) { chosenSubscriptions = nil } }]
    }

    /// Turn On, Turn Off and Remove for the chosen subscriptions, over the page's bottom edge.
    private var subscriptionSelectionBar: some View {
        let chosen = chosenSubscriptions ?? []
        return SelectionActionBar(actions: [
            .init(title: L10n.text("Turn On"), identifier: "sources.subscriptions.turnOn") { Task { await store.setSubscriptions(chosen, enabled: true) } },
            .init(title: L10n.text("Turn Off"), identifier: "sources.subscriptions.turnOff") { Task { await store.setSubscriptions(chosen, enabled: false) } },
            .init(title: L10n.text("Remove"), destructive: true, identifier: "sources.subscriptions.remove") { confirmsRemovingChosen = true },
        ], disabled: chosen.isEmpty || store.importing)
        .alert(L10n.text("Remove %lld Subscriptions", chosen.count), isPresented: $confirmsRemovingChosen) {
            Button(L10n.text("Remove"), role: .destructive) {
                store.removeSubscriptions(chosen)
                withAnimation(.smooth(duration: 0.25)) { chosenSubscriptions = nil }
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }
    #else
    private let selecting = false
    private func selectButtons(_ shown: [SubscriptionEntry]) -> [LibraryHeaderButton] { [] }
    #endif

    private func linkedCard(_ entry: SubscriptionEntry, card opening: (opens: SourceGroup, sites: [Site])?) -> some View {
        #if os(tvOS)
        let card = SubscriptionCard(entry: entry, sites: opening?.sites ?? [])
        #else
        let card = SubscriptionCard(entry: entry, sites: opening?.sites ?? [], reservesSwitch: true)
        #endif
        return RouteLink { Self.destination(entry, card: opening) } label: { card }
        .tileButton()
        // Built when the menu opens, not with the card: the page draws every card again whenever the store changes,
        // and each card's menu, made up front, cost a few hundred cards' worth of menu items and icons at a time on a
        // long list (#7701, #7633).
        .contextMenu { DeferredMenuItems { subscriptionMenu(entry) } }
        #if !os(tvOS)
        // Sorted by name or status, a card moved would change the merge order and stay where it is,
        // though it can still be dragged into a group card (#11123).
        .modifier(SubscriptionReordering(address: entry.address,
                                         canDrag: subscriptionOrder == .custom || !store.sourceFolders.isEmpty,
                                         canReorder: subscriptionOrder == .custom,
                                         target: $subscriptionDropTarget) {
            store.moveSubscription(address: $0, toAddress: entry.address)
        })
        #endif
        .accessibilityIdentifier("sources.subscription." + entry.title)
    }

    /// Refresh, on or off, its settings page and Remove: a subscription's menu wherever it shows.
    @ViewBuilder func subscriptionMenu(_ entry: SubscriptionEntry) -> some View {
            Button { Task { await store.refreshSubscription(entry) } } label: {
                Label(L10n.text("Refresh"), menuIcon: "arrow.clockwise")
            }
            .disabled(store.importing || !entry.enabled)
            Button { Task { await store.setSubscription(entry, enabled: !entry.enabled) } } label: {
                Label(L10n.text(entry.enabled ? "Turn Off" : "Turn On"), systemImage: entry.enabled ? "pause.circle" : "play.circle")
            }
            .disabled(store.importing)
            Button { open { Self.settingsPage(entry) } } label: {
                Label(L10n.text("Subscription Settings"), menuIcon: "slider.horizontal.3")
            }
            if !store.sourceFolders.isEmpty, let document = store.documents[entry.address],
               !SourceFolders.groupableSites(in: document).isEmpty {
                #if os(tvOS)
                ForEach(store.sourceFolders.folders) { folder in
                    Button { store.moveSubscription(entry.address, toFolder: folder.id) } label: {
                        Label(L10n.text("Move to “%@”", folder.name), menuIcon: "folder")
                    }
                }
                #else
                Menu {
                    ForEach(store.sourceFolders.folders) { folder in
                        Button { store.moveSubscription(entry.address, toFolder: folder.id) } label: {
                            Label(L10n.text("Move to “%@”", folder.name), menuIcon: "folder")
                        }
                    }
                } label: { Label(L10n.text("Add to Group"), menuIcon: "folder") }
                #endif
            }
            // What every source of this subscription leaves in Playback History (#8501, #2538), in one choice.
            if let document = store.documents[entry.address] { SourceHistoryMenu(subscription: document, title: entry.title) }
            // tvOS has no pasteboard.
            #if !os(tvOS)
            Button {
                // The address the row stands for, to share or paste elsewhere (#3466).
                #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.address, forType: .string)
                #else
                UIPasteboard.general.string = entry.address
                #endif
            } label: {
                Label(L10n.text("Copy"), menuIcon: "doc.on.doc")
            }
            #endif
            #if !os(tvOS)
            // Reorder from where the subscription sits (#5171); Apple TV does this on its own page.
            if subscriptionOrder == .custom, let index = store.subscriptions.firstIndex(where: { $0.address == entry.address }) {
                // Straight to an end as well as one place: a new subscription at the back of a long
                // list otherwise takes a tap per place to bring forward (#5008, #6648). The ends only
                // show where they move further than the one-place buttons, as on Apple TV's page.
                if index > 1 {
                    Button { store.moveSubscription(entry, toTop: true) } label: {
                        Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line")
                    }
                }
                Button { store.moveSubscription(entry, by: -1) } label: {
                    Label(L10n.text("Move Up"), menuIcon: "arrow.up")
                }
                .disabled(index == 0)
                Button { store.moveSubscription(entry, by: 1) } label: {
                    Label(L10n.text("Move Down"), menuIcon: "arrow.down")
                }
                .disabled(index == store.subscriptions.count - 1)
                if index < store.subscriptions.count - 2 {
                    Button { store.moveSubscription(entry, toTop: false) } label: {
                        Label(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line")
                    }
                }
            }
            #endif
            // A directory added this among hundreds, all switched off (#11775): the rest of that batch
            // still off goes with it in one choice. One turned on since is kept, as are other lists'.
            let batch = entry.switchedOffFromSameDirectory(in: store.subscriptions)
            if batch.count > 1 {
                Button(role: .destructive) { removingDirectoryBatch = entry } label: {
                    Label(L10n.text("Remove %lld Switched-Off from This Directory", batch.count), menuIcon: "trash")
                }
                .tint(.red)
            }
            Button(role: .destructive) { removing = entry } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                .tint(.red)
    }

    /// Where a subscription's card or row goes: its sources. One that's off, failed or empty opens its sources' page too,
    /// which says why there are none and offers Turn On or Refresh; its settings are that page's slider button. Apple TV
    /// keeps its settings page for those, where its sources' page has no such state.
    @MainActor @ViewBuilder static func destination(_ entry: SubscriptionEntry, card opening: (opens: SourceGroup, sites: [Site])?) -> some View {
        #if os(tvOS)
        if entry.enabled, let group = opening?.opens, !group.sites.isEmpty {
            SitesView(only: group.id)
        } else {
            settingsPage(entry)
        }
        #else
        if entry.enabled, let group = opening?.opens, group.id != entry.address, !group.sites.isEmpty {
            SitesView(only: group.id)
        } else if entry.enabled {
            // Falls back to the sources page unless the subscription is a single live
            // playlist (or a single imported site), which opens directly (#11348).
            LocalSubscriptionPage(address: entry.address)
        } else {
            SitesView(only: entry.address)
        }
        #endif
    }

    /// A subscription's own page: on or off, name, address, refresh, order and Remove.
    @MainActor @ViewBuilder static func settingsPage(_ entry: SubscriptionEntry) -> some View {
        #if os(tvOS)
        TVSubscriptionPage(entry: entry)
        #else
        SubscriptionDetailView(entry: entry)
        #endif
    }

    // MARK: Cloud drives and accounts

    /// A common list so a pinned server can go ahead of an unpinned provider, not just to the top of the servers.
    private enum DriveEntry: Identifiable {
        case provider(CloudProvider), server(AListServer)

        var id: String {
            switch self {
            case .provider(let provider): provider.filesDrive.key
            case .server(let server): CloudDrivePins.identity(for: .alist(server))
            }
        }
    }

    private func toggleDrivePin(_ key: String, profile: Profile) {
        // A context menu belonging to a closed profile must not write into the one now open.
        guard store.profile.id == profile.id, Profiles.shared.currentID == profile.id else { return }
        let defaults = Profiles.shared.defaults(for: profile)
        drivePins = CloudDrivePins.toggle(key, defaults: defaults)
    }

    private var driveSection: some View {
        let providers = CloudProvider.shown(store)
        let connected = providers.filter { $0.isSignedIn(accounts) }.count
        // With the switch on, only the signed-in drives stay; when none is, all of them do, so there is
        // still a drive to sign in to (#4010).
        let shownDrives = hidesSignedOut && connected > 0 ? providers.filter { $0.isSignedIn(accounts) } : providers
        let profile = store.profile
        let entries = CloudDrivePins.arrange(shownDrives.map(DriveEntry.provider) + servers.map(DriveEntry.server), pinned: drivePins, key: \.id)
        return LibrarySection(id: "drives", title: L10n.text("Cloud Drives"), count: connected,
                              countLabel: L10n.text("%lld connected", connected),
                              footer: LibraryNote.drives(store.extrasUnlocked)) {
            if let driveActionError { StatusNotice(text: driveActionError) }
            LibraryGrid(minimum: LibraryMetrics.tileMin) {
                ForEach(entries) { entry in
                    switch entry {
                    case .provider(let provider):
                        let signedIn = provider.isSignedIn(accounts)
                        Group {
                            // A signed-in drive opens its files.
                            if signedIn {
                                let drive = provider.filesDrive
                                RouteLink { CloudFolderView(drive: drive, folder: drive.root, name: drive.name) } label: {
                                    DriveTile(provider: provider, signedIn: true)
                                }
                            } else {
                                Button { if signedIn { signingOut = provider } else { signingIn = provider } } label: {
                                    DriveTile(provider: provider, signedIn: signedIn)
                                }
                            }
                        }
                        .tileButton()
                        .contextMenu {
                            Button { toggleDrivePin(entry.id, profile: profile) } label: {
                                Label(L10n.text(drivePins.contains(entry.id) ? "Unpin" : "Pin to Top"),
                                      menuIcon: "pin")
                            }
                            if signedIn {
                                Button { signingIn = provider } label: { Label(L10n.text("Sign In Again"), menuIcon: "arrow.clockwise") }
                                Button(role: .destructive) { signOut(provider) } label: {
                                    Label(L10n.text("Sign Out"), menuIcon: "rectangle.portrait.and.arrow.right")
                                }
                            } else {
                                Button { signingIn = provider } label: { Label(L10n.text("Sign In"), menuIcon: "person.crop.circle.badge.plus") }
                            }
                            if signedIn, let service = QuarkTV.Service(rawValue: provider.rawValue), !QuarkTV.isSignedIn(service) {
                                Button { tvSignIn = DriveTVSignIn.drive(service) } label: {
                                    Label(DriveTVSignIn.title(DriveTVSignIn.drive(service)), menuIcon: "tv")
                                }
                            }
                        }
                        .accessibilityIdentifier("sources.drive." + provider.rawValue)
                        // On the tile, so the iPhone's and iPad's popover points at it, not at the section.
                        .confirmationDialog(L10n.text("Sign Out of %@", provider.name),
                                            isPresented: Binding(get: { signingOut == provider }, set: { if !$0 { signingOut = nil } }),
                                            titleVisibility: .visible) {
                            Button(L10n.text("Sign Out"), role: .destructive) { signOut(provider) }
                            Button(L10n.text("Sign In Again")) { signingIn = provider }
                            Button(L10n.text("Cancel"), role: .cancel) {}
                        }
                    case .server(let server):
                        let drive = CloudFilesDrive.alist(server)
                        RouteLink { CloudFolderView(drive: drive, folder: server.root, name: server.name) } label: {
                            ConnectTile(title: server.name, status: URL(string: server.address)?.host ?? server.address, connected: false, tint: drive.tint) {
                                GlyphTile(symbol: "k-server-teal", tint: drive.tint, size: LibraryMetrics.tileIcon)
                            }
                        }
                        .tileButton()
                        .contextMenu {
                            Button { toggleDrivePin(entry.id, profile: profile) } label: {
                                Label(L10n.text(drivePins.contains(entry.id) ? "Unpin" : "Pin to Top"),
                                      menuIcon: "pin")
                            }
                            Button(L10n.text("Edit Server"), menuIcon: "pencil") { editingServer = server }
                            Button(L10n.text("Remove Server"), menuIcon: "trash", role: .destructive) { removingServer = server }
                        }
                        .accessibilityIdentifier("sources.server." + server.name)
                        // On the tile, as Sign Out is: hung on the whole page, the iPad's popover pointed at the
                        // page's edge and the buttons were cut off (#7236).
                        .confirmationDialog(L10n.text("Remove %@ from Cloud Files?", server.name),
                                            isPresented: Binding(get: { removingServer == server },
                                                                 set: { if !$0 { removingServer = nil } }),
                                            titleVisibility: .visible) {
                            Button(L10n.text("Remove Server"), role: .destructive) {
                                do { try AListServers.remove(server.id); driveActionError = nil } catch { driveActionError = error.localizedDescription }
                                reload()
                            }
                            Button(L10n.text("Cancel"), role: .cancel) {}
                        }
                    }
                }
                Button { editingServer = AListServer(name: "", address: "") } label: {
                    ConnectTile(title: L10n.text("Add Server"), status: "", connected: false, tint: .secondary) {
                        GlyphTile(symbol: "k-plus-square-gray", tint: .primary, size: LibraryMetrics.tileIcon)
                    }
                }
                .tileButton()
                .accessibilityIdentifier("sources.addServer")
            }
            #if !os(tvOS)
            .animation(ContinuousMotion.rows, value: entries.map(\.id))
            #endif
            driveTVTiles
            #if !os(tvOS)
            // The switch is offered when there is something to hide and something to keep (#4010).
            if connected > 0, connected < providers.count {
                Toggle(isOn: $hidesSignedOut) {
                    Text(L10n.text("Hide Signed-Out Drives")).font(LibraryFont.footnote)
                }
                .toggleStyle(.switch).settingsSwitch()
                .padding(.top, 2)
                .accessibilityIdentifier("sources.hideSignedOut")
            }
            #endif
        }
    }

    /// Original Quality: the TV sign-ins of Quark and UC (#7288), which play originals that the web refuses free accounts.
    /// Under the drives once one of them is signed in, as tiles like theirs.
    @ViewBuilder private var driveTVTiles: some View {
        let _ = tvRevision
        let shown = DriveTVSignIn.shown(accounts)
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                Text(L10n.text("Original Quality")).font(LibraryFont.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .accessibilityAddTraits(.isHeader)
                LibraryGrid(minimum: LibraryMetrics.tileMin) {
                    ForEach(shown, id: \.self) { service in
                        let on = QuarkTV.isSignedIn(service)
                        Button { if on { tvSigningOut = service } else { tvSignIn = DriveTVSignIn.drive(service) } } label: {
                            ConnectTile(title: DriveTVSignIn.row(service), status: L10n.text(on ? "Signed In" : "Sign In"), connected: on, tint: .orange) {
                                GlyphTile(symbol: "k-tv-star-orange", tint: .orange, size: LibraryMetrics.tileIcon)
                            }
                        }
                        .tileButton()
                        .contextMenu {
                            if on {
                                Button(role: .destructive) { tvSigningOut = service } label: {
                                    Label(L10n.text("Sign Out"), menuIcon: "rectangle.portrait.and.arrow.right")
                                }
                            } else {
                                Button { tvSignIn = DriveTVSignIn.drive(service) } label: { Label(L10n.text("Sign In"), menuIcon: "person.crop.circle.badge.plus") }
                            }
                        }
                        .accessibilityIdentifier("sources.driveTV." + service.rawValue)
                        .confirmationDialog(L10n.text("Sign Out of %@", DriveTVSignIn.row(service)),
                                            isPresented: Binding(get: { tvSigningOut == service }, set: { if !$0 { tvSigningOut = nil } }),
                                            titleVisibility: .visible) {
                            Button(L10n.text("Sign Out"), role: .destructive) {
                                do { try QuarkTV.signOut(service); driveActionError = nil } catch { driveActionError = error.localizedDescription }
                                tvRevision += 1
                            }
                            Button(L10n.text("Cancel"), role: .cancel) {}
                        }
                    }
                }
                Text(L10n.text(DriveTVSignIn.footer)).font(LibraryFont.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
            .padding(.top, 6)
        }
    }

    #if !os(tvOS)
    /// Folders on this device (#2755): picked in the Files app or Finder and kept by bookmark, and on iPhone and iPad the
    /// app's own folder in Files. Their files play where they are, as a WebDAV share's do. Apple TV has no files to pick.
    private var localSection: some View {
        LibrarySection(id: "local", title: L10n.text("Local Files"), footer: localError ?? Self.localFooter) {
            LibraryGrid(minimum: LibraryMetrics.tileMin) {
                ForEach(localFolders) { folder in
                    let drive = CloudFilesDrive.local(folder)
                    RouteLink { CloudFolderView(drive: drive, folder: drive.root, name: folder.name) } label: {
                        ConnectTile(title: folder.name, status: Self.place(of: folder), connected: false, tint: drive.tint) {
                            GlyphTile(symbol: folder.bookmark == nil ? "k-smartphone-blue" : "k-folder-blue", tint: drive.tint, size: LibraryMetrics.tileIcon)
                        }
                    }
                    .tileButton()
                    .contextMenu {
                        // Liked, it opens from Favorites as a folder inside a drive does (#4375).
                        FavoriteMenuButton(item: Self.favorite(folder), name: folder.name)
                        if folder.bookmark != nil {
                            Button(L10n.text("Remove Folder"), menuIcon: "trash", role: .destructive) { removingFolder = folder }
                        }
                    }
                    .accessibilityIdentifier("sources.local." + folder.name)
                    .confirmationDialog(L10n.text("Remove %@ from Cloud Files?", folder.name),
                                        isPresented: Binding(get: { removingFolder == folder },
                                                             set: { if !$0 { removingFolder = nil } }),
                                        titleVisibility: .visible) {
                        Button(L10n.text("Remove Folder"), role: .destructive) {
                            do {
                                try LocalFolders.remove(folder.id)
                                store.favorites.remove([Self.favorite(folder)])
                                localError = nil
                            } catch { localError = error.localizedDescription }
                            reload()
                        }
                        Button(L10n.text("Cancel"), role: .cancel) {}
                    } message: {
                        Text(L10n.text("Its files stay where they are."))
                    }
                }
                Button { picksFolder = true; picks = true } label: {
                    ConnectTile(title: L10n.text("Add Folder"), status: "", connected: false, tint: .secondary) {
                        GlyphTile(symbol: "k-plus-square-gray", tint: .primary, size: LibraryMetrics.tileIcon)
                    }
                }
                .tileButton()
                .accessibilityIdentifier("sources.addFolder")
                Button { picksFolder = false; picks = true } label: {
                    ConnectTile(title: L10n.text("Play a File"), status: "", connected: false, tint: .secondary) {
                        GlyphTile(symbol: "k-play-cyan", tint: .cyan, size: LibraryMetrics.tileIcon)
                    }
                }
                .tileButton()
                .accessibilityIdentifier("sources.playFile")
                PhotosVideoTile(failure: $localError)
            }
            .animation(ContinuousMotion.rows, value: localFolders.map(\.id))
        }
    }

    /// The whole folder as a favorite, under Cloud Files with the other folders (#4375).
    private static func favorite(_ folder: LocalFolder) -> FavoriteItem {
        let drive = CloudFilesDrive.local(folder)
        return .cloud(FavoriteCloudFile(driveKey: drive.key, folderID: drive.root, folderName: folder.name,
                                        fileID: drive.root, fileName: folder.name, size: 0, isFolder: true))
    }

    private static var localFooter: String {
        #if os(iOS)
        L10n.text("Add a folder from the Files app: on this device, a USB drive, a file server or iCloud Drive. Videos put in Files › %@ show under On This Device. Nothing is copied: videos play where they are.", appFolder)
        #else
        L10n.text("Add a folder on this Mac or a drive attached to it. Nothing is copied: videos play where they are.")
        #endif
    }

    /// Where a folder is, under its name.
    private static func place(of folder: LocalFolder) -> String {
        #if os(iOS)
        // The tile has room for Files' place alone; the footer gives the whole path.
        if folder.bookmark == nil { return device }
        // A sandbox path means nothing to the viewer; iCloud Drive's does have a name.
        return folder.path.contains("/Mobile Documents/") ? L10n.text("iCloud Drive") : ""
        #else
        return (folder.path as NSString).abbreviatingWithTildeInPath
        #endif
    }

    #if os(iOS)
    /// The app's folder as Files names it: On My iPhone › Yingxia.
    private static var appFolder: String {
        let app = Bundle.main.localizedInfoDictionary?["CFBundleDisplayName"] as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Yingxia"
        return device + " › " + app
    }

    private static var device: String {
        UIDevice.current.userInterfaceIdiom == .pad ? L10n.text("On My iPad") : L10n.text("On My iPhone")
    }
    #endif
    #endif

    private var accountSection: some View {
        // Folded only on the overview (#10986): the Accounts filter and the section's own page are where a
        // viewer went to sign in, and Apple TV has no header buttons to unfold it with.
        #if os(tvOS)
        let folded = false
        #else
        let folded = hidesAccounts && page == nil && filter == .all
        #endif
        return LibrarySection(id: "accounts", title: L10n.text("Accounts"), count: platformAccounts.filter(\.signedIn).count,
                              countLabel: L10n.text("%lld signed in", platformAccounts.filter(\.signedIn).count),
                              headerButtons: page == nil && filter == .all
                                  ? [.init(title: L10n.text(folded ? "Show" : "Hide"), id: "sources.accounts.toggle") {
                                      withAnimation(.smooth(duration: 0.25)) { hidesAccounts.toggle() }
                                  }] : [],
                              footer: folded ? nil : L10n.text("Sign in to the platforms whose videos and live rooms you watch, for your follows and higher quality.")) {
            if !folded {
                LibraryGrid(minimum: LibraryMetrics.tileMin) {
                    ForEach(platformAccounts) { account in
                        RouteLink { account.page } label: { AccountTile(account: account) }
                            .tileButton()
                            .accessibilityIdentifier("sources.account." + account.id)
                    }
                }
            }
        }
    }

    // MARK: Live TV, music, manga and novels

    private var liveSection: some View {
        let hidden = store.allLiveSources.filter(store.hiddenLiveSources.contains).count
        let platforms = store.livePluginPlatforms.count
        return LibrarySection(id: "live", title: L10n.text("Live TV"), count: store.allLiveSources.count,
                              footer: store.extrasUnlocked ? L10n.text("Live platforms added as AngelLive plugins show in Live TV.") : nil) {
            LibraryGrid(minimum: LibraryMetrics.rowMin) {
                if store.extrasUnlocked || !store.livePlugins.isEmpty {
                    RouteLink { LivePluginsView() } label: {
                        LibraryRow(symbol: "k-radio-tower-red", tint: .red, title: L10n.text("Live Plugins"),
                                   value: platforms == 0 ? L10n.text("Add AngelLive plugins") : L10n.text("%lld platforms", platforms))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.livePlugins")
                }
                ForEach(store.livePlugins.map(SubscriptionExtra.livePlugin)) { extraRow($0) }
                // The way to the channels themselves (#9516): Live TV, then the playlists that aren't hidden. Only the first
                // few are rows here, so a long subscription doesn't push the later sections down the page; Live TV has them all.
                if !store.liveSources.isEmpty {
                    Button { store.section = .live } label: {
                        LibraryRow(symbol: "k-radio-tower-red", tint: .red, title: L10n.text("Watch Live"),
                                   value: L10n.text("%lld live playlists", store.liveSources.count))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.watchLive")
                    ForEach(store.liveSources.prefix(6)) { source in
                        RouteLink { ChannelListView(source: source) } label: {
                            LibraryRow(symbol: "k-monitor-rose", tint: Brand.rose, title: source.name)
                        }
                        .tileButton()
                        .accessibilityIdentifier("sources.live." + SourceLists.accessibilityID(source.id))
                    }
                }
                if !store.allLiveSources.isEmpty {
                    RouteLink { LiveSourcesEditor(presented: false) } label: {
                        LibraryRow(symbol: "k-monitor-rose", tint: Brand.rose, title: L10n.text("Hide or Show Live TV"),
                                   value: hidden > 0 ? L10n.text("%lld hidden", hidden) : L10n.text("%lld live playlists", store.allLiveSources.count))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.hiddenLive")
                }
            }
        }
    }

    /// The music sources actually in use (#9131): switched-off channels, LX sources, extensions and
    /// spider sources don't count, as their own rows' "on" counts already said.
    private var musicSourceCount: Int {
        let _ = store.sourceKindsRevision
        let preferences = store.music.preferences
        let channels = (CloudMusic.current?.channels ?? []).filter { preferences.enabled($0.id) }.count
        let spiders = preferences.enabled(.spider)
            ? MusicSpiders.shared.all.filter { preferences.enabled(.spiderSource($0.id)) }.count : 0
        return channels + store.lxSources.filter(\.enabled).count + musicExtensions.filter(\.enabled).count
            + spiders + MusicOwnModel.shared.servers.count
    }

    /// Where Music's songs come from (they were in Music Settings): one page per kind. The kinds are the single
    /// entry point here; their contents belong on those pages, not spelled out again on this top-level section.
    /// In particular, listing every LX source here made this section grow one row per source added, so with many
    /// sources it pushed every later section far down the page — even though each source is already on the LX
    /// Music Sources page this row links to (the same way extensions and spider sources stay on their own pages).
    private var musicSection: some View {
        return LibrarySection(id: "music", title: L10n.text("Music"), count: musicSourceCount) {
            LibraryGrid(minimum: LibraryMetrics.rowMin) {
                ForEach(MusicSourceKind.shown) { kind in
                    RouteLink { MusicSourcesPage(kind: kind) } label: {
                        LibraryRow(symbol: kind.icon, tint: kind.tint, title: kind.title, value: musicValue(kind))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.music." + kind.rawValue)
                }
            }
        }
    }

    /// How many of a kind there are (and on), or nothing while there are none.
    private func musicValue(_ kind: MusicSourceKind) -> String? {
        let own = MusicOwnModel.shared
        switch kind {
        case .order: return nil
        case .channels:
            let channels = CloudMusic.current?.channels ?? []
            return channels.isEmpty ? nil : L10n.text("%lld on", channels.filter { store.music.preferences.enabled($0.id) }.count)
        case .lx: return store.lxSources.isEmpty ? nil : L10n.text("%lld on", store.lxSources.filter(\.enabled).count)
        case .extensions: return musicExtensions.isEmpty ? nil : L10n.text("%lld on", musicExtensions.filter(\.enabled).count)
        case .spiders:
            let preferences = store.music.preferences
            let count = preferences.enabled(.spider)
                ? MusicSpiders.shared.all.filter { preferences.enabled(.spiderSource($0.id)) }.count : 0
            return MusicSpiders.shared.all.isEmpty ? nil : L10n.text("%lld on", count)
        case .radio:
            let stations = RadioStations.shared.all.count
            return stations == 0 ? nil : L10n.text("%lld stations", stations)
        case .servers: return own.servers.isEmpty ? nil : L10n.text("%lld servers", own.servers.count)
        case .local: return own.localSongs > 0 ? MusicCount.songs(own.localSongs) : nil
        }
    }

    private var mangaSection: some View {
        let sources = MangaStore.shared.sources
        return LibrarySection(id: "manga", title: L10n.text("Manga"),
                              count: MangaStore.shared.repositories.isEmpty ? sources.count : MangaStore.shared.repositories.count,
                              footer: MangaStore.shared.repositories.isEmpty ? nil
                                  : L10n.text("Manga shows while a Venera comic source list is among your subscriptions.")) {
            LibraryGrid(minimum: LibraryMetrics.rowMin) {
                ForEach(MangaStore.shared.repositories.map(SubscriptionExtra.manga)) { extraRow($0) }
                RouteLink { MangaSourcesView() } label: {
                    LibraryRow(symbol: "k-book-open-orange", tint: .orange, title: L10n.text("Comic Sources"),
                               value: sources.isEmpty ? nil : L10n.text("%lld sources", sources.count))
                }
                .tileButton()
            }
        }
    }

    private var novelSection: some View {
        let novels = NovelStore.shared
        return LibrarySection(id: "novels", title: L10n.text("Novels"), count: novels.enabledKeys.count,
                              footer: L10n.text("Novels shows while a Legado book source list is among your subscriptions.")) {
            LibraryGrid(minimum: LibraryMetrics.rowMin) {
                ForEach(novels.lists.map { SubscriptionExtra.novel($0.address) }) { extraRow($0) }
                RouteLink { NovelSourcesView() } label: {
                    LibraryRow(symbol: "k-book-green", tint: .green, title: L10n.text("Book Sources"),
                               value: L10n.text("%lld on", novels.enabledKeys.count))
                }
                .tileButton()
            }
        }
    }

    /// RSS lives here rather than as a section of its own: one row opens the RSS page (feeds, articles, Add, OPML),
    /// with the unread count. The feeds themselves stay on that page, so an OPML directory doesn't grow this one.
    private var rssSection: some View {
        let feeds = FeedStore.shared
        return LibrarySection(id: "rss", title: L10n.text("RSS"), count: feeds.feeds.count) {
            LibraryGrid(minimum: LibraryMetrics.rowMin) {
                RouteLink { FeedView() } label: {
                    LibraryRow(symbol: "k-rss-orange", tint: .orange, title: L10n.text("All Feeds"),
                               value: feeds.unreadCount > 0 ? L10n.text("%lld unread", feeds.unreadCount) : nil)
                }
                .tileButton()
                .accessibilityIdentifier("sources.rss")
            }
        }
    }

    /// A live plugin, LX Music source, or comic or book source list: its page, and in its menu on or off (music) and Remove.
    private func extraRow(_ extra: SubscriptionExtra) -> some View {
        RouteLink { extra.page } label: {
            LibraryRow(symbol: extra.libraryIcon, tint: extra.tint, title: extra.title, value: extra.sectionValue, dimmed: extra.isOff)
        }
        .tileButton()
        .contextMenu { extraMenu(extra) }
        .accessibilityIdentifier("sources.extra." + extra.id)
    }

    /// On or off (music) and Remove.
    @ViewBuilder func extraMenu(_ extra: SubscriptionExtra) -> some View {
            if let source = extra.lxSource {
                Button { LXSourceLibrary.shared.setEnabled(source.id, !source.enabled) } label: {
                    Label(L10n.text(source.enabled ? "Turn Off" : "Turn On"), systemImage: source.enabled ? "pause.circle" : "play.circle")
                }
            }
            // tvOS has no pasteboard.
            #if !os(tvOS)
            Button {
                // The entry's own identifier: the list's address, or the source's id, to share elsewhere (#3501).
                #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(extra.id, forType: .string)
                #else
                UIPasteboard.general.string = extra.id
                #endif
            } label: {
                Label(L10n.text("Copy"), menuIcon: "doc.on.doc")
            }
            #endif
            Button(role: .destructive) { extra.remove() } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                .tint(.red)
    }

    // MARK: Manage

    private func manageSection(sites: [Site]) -> some View {
        let hidden = store.sourceGroups(includeHidden: false).first { $0.kind == .hidden }?.sites.count ?? 0
        let removable = store.subscriptions.count + SubscriptionExtra.all(store).count
        return LibrarySection(id: "manage", title: L10n.text("Manage")) {
            LibraryGrid(minimum: LibraryMetrics.rowMin) {
                // The viewer's own groups, on a page of their own (#10954): a group's card only stands in the
                // unfiltered, unselecting Subscriptions view, so its menu was the only way to rename or delete it and
                // out of that view there was none. The page lists every group with the card menu's actions, and
                // New Group, so this row always leads to them.
                RouteLink { SourceGroupsView() } label: {
                    LibraryRow(symbol: "k-folder-blue", tint: .blue, title: L10n.text("Groups"),
                               value: store.sourceFolders.isEmpty ? L10n.text("Your own group for sources")
                                   : L10n.text("%lld groups", store.sourceFolders.folders.count))
                }
                .tileButton()
                .accessibilityIdentifier("sources.groups")
                if store.subscription != nil {
                    Button { hidingSources = true } label: {
                        LibraryRow(symbol: "k-eye-off-teal", tint: .teal, title: L10n.text("Hide or Show Sources"),
                                   value: hidden > 0 ? L10n.text("%lld hidden", hidden) : L10n.text("All shown"))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.hiddenSources")
                }
                if !sites.isEmpty {
                    RouteLink { SourceCheckView() } label: { CheckSourcesRow() }
                    .tileButton()
                    .accessibilityIdentifier("sources.check")
                }
                if sites.count > 1 {
                    Button { arrangingOrder = true } label: {
                        LibraryRow(symbol: "k-sort-indigo", tint: .indigo, title: L10n.text("Custom Search Order"),
                                   value: L10n.text(store.sourceOrder.enabled ? "On" : "Off"))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.order")
                }
                #if !os(tvOS)
                // Apple TV moves a subscription on its own page instead (#1184).
                if store.subscriptions.count > 1 {
                    RouteLink { ArrangeSubscriptionsView() } label: {
                        LibraryRow(symbol: "k-list-blue", tint: .blue, title: L10n.text("Arrange Subscriptions"),
                                   value: L10n.text("Earlier ones win duplicates"))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.arrangeSubscriptions")
                }
                #endif
                // What Python and JavaScript sources read through ENV: drive sign-ins and the viewer's own cookies.
                if sites.contains(where: DriveAccess.applies(to:)) {
                    RouteLink { SourceVariablesView() } label: {
                        LibraryRow(symbol: "k-key-round-orange", tint: .orange, title: L10n.text("Source Variables"),
                                   value: L10n.text("Cookies and sign-ins for sources"))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.variables")
                }
                // Only when the subscription lists DoH servers to choose from (#3661).
                if !EncryptedDNS.shared.providers.isEmpty {
                    RouteLink { EncryptedDNSView() } label: {
                        LibraryRow(symbol: "k-globe-mint", tint: .mint, title: L10n.text("DNS over HTTPS"), value: EncryptedDNSView.summary)
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.doh")
                }
                if store.hasRefreshableSources {
                    let mode = SubscriptionAutoUpdate(rawValue: autoUpdateInterval) ?? .off
                    let row = LibraryRow(symbol: "k-rotate-cw-green", tint: .green, title: L10n.text("Auto Update Subscriptions"),
                                         value: mode.title, choice: true)
                    Group {
                        #if os(tvOS)
                        // A press steps to the next choice, as the other Apple TV choice rows do.
                        Button { autoUpdateInterval = mode.next.rawValue } label: { row }
                        #else
                        Menu {
                            Picker(L10n.text("Auto Update Subscriptions"), selection: $autoUpdateInterval) {
                                ForEach(SubscriptionAutoUpdate.allCases) { Text($0.title).tag($0.rawValue) }
                            }
                            .pickerStyle(.inline)
                        } label: { row }
                        #endif
                    }
                    .tileButton()
                    .accessibilityIdentifier("settings.autoUpdateSubscriptions")
                    .accessibilityValue(mode.title)
                }
                // Even one subscription needs a visible way out (#10900, #10908): with the row hidden at one,
                // only the card's long-press menu and its own page could remove it, and neither was found.
                if removable >= 1 {
                    RouteLink {
                        #if os(tvOS)
                        TVRemoveSubscriptionsPage()
                        #else
                        RemoveSubscriptionsView()
                        #endif
                    } label: {
                        LibraryRow(symbol: "k-trash-red", tint: .red, title: L10n.text("Remove Subscriptions"),
                                   value: removable > 1 ? L10n.text("Several at once") : nil)
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.removeSubscriptions")
                }
                #if !os(tvOS)
                // Apple TV turns a subscription off on its own page (#1184); a batch switch is iPhone and iPad and Mac.
                if store.subscriptions.count > 1 {
                    RouteLink { TurnSubscriptionsView() } label: {
                        LibraryRow(symbol: "k-toggle-green", tint: .green, title: L10n.text("Turn Subscriptions On or Off"),
                                   value: L10n.text("Turn several on or off"))
                    }
                    .tileButton()
                    .accessibilityIdentifier("sources.turnSubscriptions")
                }
                #endif
            }
        }
    }

    // MARK: Actions

    private func openAdd() {
        store.importError = nil
        #if os(tvOS)
        open { TVAddSourcePage() }
        #else
        adding = true
        #endif
    }

    private func open<V: View>(@ViewBuilder _ page: @escaping @MainActor () -> V) {
        let route = Route(page: V.self) { AnyView(page()) }
        if let openRoute { openRoute(route) } else { pushed = route }
    }

    #if !os(tvOS)
    /// Opens the sources of the subscription just added, instead of leaving it to be found in the list (#9483).
    private func openAdded() {
        guard let address = openAfterAdding else { return }
        openAfterAdding = nil
        guard let entry = store.subscriptions.first(where: { $0.address == address }), entry.enabled else { return }
        // As its card does: a Telegram channel's source is in the Telegram group, not in one of its own.
        let card = SubscriptionFiling.card(for: entry, document: store.documents[entry.address], groups: store.sourceGroups(includeHidden: false))
        open { Self.destination(entry, card: card) }
    }
    #endif

    private func reload() {
        subscriptionUses = SubscriptionUse.latest(history: store.playbackHistory.entries)
        accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        platformAccounts = LibraryAccount.all(store)
        servers = AListServers.load()
        drivePins = CloudDrivePins.load(defaults: Profiles.shared.currentDefaults)
        musicExtensions = MusicExtensionLibrary.shared.extensions
        #if !os(tvOS)
        localFolders = LocalFolders.folders()
        #endif
    }

    private func signOut(_ provider: CloudProvider) {
        do { try CloudProvider.signOut(provider); driveActionError = nil } catch { driveActionError = error.localizedDescription }
        reload()
    }

    #if DEBUG
    private func qaSourceGroup(_ spec: String) async {
        let parts = spec.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return }
        let keys = Set(parts[1].split(separator: ",").map(String.init))
        if keys.isEmpty {
            if store.sourceFolders.folders.allSatisfy({ $0.name != parts[0] }) { store.newSourceFolder(named: parts[0], with: nil) }
            return
        }
        func listed() -> [Site] { store.subscription?.sites.filter { keys.contains($0.sourceKey) || keys.contains($0.key) } ?? [] }
        // Waits for every subscription that brings them to load.
        for _ in 0..<60 where Set(listed().map(\.sourceKey)).count < keys.count { try? await Task.sleep(for: .milliseconds(500)) }
        guard let config = store.subscription else { return }
        let sites = listed()
        guard store.sourceFolders.folders.allSatisfy({ $0.name != parts[0] }) else { return }
        store.sourceFolders.create(named: parts[0], with: sites, origin: config.origin)
    }
    #endif
}

/// The subscription's DNS-over-HTTPS servers (#3661): off, or the one that looks up the app's own requests
/// (`EncryptedDNS`).
struct EncryptedDNSView: View {
    private var dns: EncryptedDNS { .shared }

    /// The Manage row's value: the server in use, or why none is.
    @MainActor static var summary: String {
        switch EncryptedDNS.shared.state {
        case .off: L10n.text("Off")
        case .checking: L10n.text("Checking…")
        case .on(let provider): provider.name
        case .unreachable: L10n.text("Server didn't answer")
        }
    }

    var body: some View {
        SettingsPage(title: L10n.text("DNS over HTTPS"), symbol: "globe") {
            SettingsGroup(footer: L10n.text("Your subscription lists these DNS-over-HTTPS servers. The one you choose looks up the addresses of the app's own requests: sources, scripts and subscription updates. Video playback and web pages keep the system's DNS, a VPN's DNS still comes first, and names on your local network may not resolve while a server is on.")) {
                row(title: L10n.text("Off"), detail: L10n.text("Use the system's DNS"), chosen: dns.choice == nil) { dns.choose(nil) }
                ForEach(dns.providers, id: \.url) { provider in
                    row(title: provider.name, detail: URL(string: provider.url)?.host() ?? provider.url, chosen: dns.choice == provider.url,
                        busy: dns.state == .checking(provider), failed: dns.state == .unreachable(provider)) { dns.choose(provider.url) }
                }
            }
            if case .unreachable(let provider) = dns.state {
                SettingsGroup(footer: L10n.text("%@ didn't answer, so the system's DNS is still in use.", provider.name)) {
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Try Again")) { dns.retry() }
                }
            }
        }
    }

    private func row(title: String, detail: String, chosen: Bool, busy: Bool = false, failed: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            #if os(tvOS)
            TVSettingsRowLabel(title: title, detail: detail, busy: busy) {
                Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)).opacity(chosen ? 1 : 0)
            }
            #else
            LabeledContent {
                if busy { ProgressView().appControlSize(.small) }
                else if chosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(systemAccent) }
            } label: {
                FormLabel(symbol: failed ? "exclamationmark.triangle.fill" : "globe", tint: failed ? Brand.amber : chosen ? .mint : .gray,
                          title: title, subtitle: detail)
            }
            #endif
        }
        #if os(tvOS)
        .glassRow()
        #else
        .formRowButton()
        // The rows choose; the system's link blue on every title read as a page of links.
        .tint(.primary)
        #endif
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The kinds the library's chips choose between.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, subscriptions, drives, accounts, live, music, manga, novels, rss, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: L10n.text("All")
        case .subscriptions: L10n.text("Subscriptions")
        case .off: L10n.text("Turned Off")
        case .drives: L10n.text("Cloud Drives")
        case .accounts: L10n.text("Accounts")
        case .live: L10n.text("Live TV")
        case .music: L10n.text("Music")
        case .manga: L10n.text("Manga")
        case .novels: L10n.text("Novels")
        case .rss: L10n.text("RSS")
        }
    }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .subscriptions: "list.bullet.rectangle"
        case .off: "pause.circle"
        case .drives: "externaldrive"
        case .accounts: "person.crop.circle"
        case .live: "dot.radiowaves.left.and.right"
        case .music: "music.note"
        case .manga: "book"
        case .novels: "text.book.closed"
        case .rss: "dot.radiowaves.up.forward"
        }
    }
    /// The chip's Kubai line glyph on iPhone, iPad and Mac.
    var line: String {
        switch self {
        case .all: "l-grid"
        case .subscriptions: "l-rss"
        case .off: "l-rss"
        case .drives: "l-cloud"
        case .accounts: "l-user-round"
        case .live: "l-radio-tower"
        case .music: "l-music"
        case .manga: "l-book-open"
        case .novels: "l-book"
        case .rss: "l-rss"
        }
    }
}

enum LibraryNote {
    static func drives(_ extras: Bool) -> String {
        #if os(tvOS)
        extras ? L10n.text("Sign in by scanning a code with the drive's phone app. Yingxia keeps the sign-in on this device and supplies it to the plugins you run.")
            : L10n.text("Sign in by scanning a code with the drive's phone app. Yingxia keeps the sign-in on this device.")
        #else
        extras ? L10n.text("Sign in on the drive's own page, or scan a code with the drive's app on another phone. Yingxia keeps the sign-in on this device and supplies it to the plugins you run.")
            : L10n.text("Sign in on the drive's own page, or scan a code with the drive's app on another phone. Yingxia keeps the sign-in on this device.")
        #endif
    }
}

/// A platform account a source signs in with: Bilibili, Douyin, or a recommended source's own sign-in.
struct LibraryAccount: Identifiable {
    enum Kind { case bilibili, douyin, source(SourceSignIn) }
    let kind: Kind
    let title: String
    let summary: String
    let signedIn: Bool
    var id: String {
        switch kind {
        case .bilibili: "bilibili"
        case .douyin: "douyin"
        case .source(let signIn): "source." + signIn.id
        }
    }
    @MainActor static func all(_ store: Store) -> [LibraryAccount] {
        guard store.extrasUnlocked else { return [] }
        let bilibili = BilibiliAccount.load(), douyin = DouyinAccount.load()
        return [LibraryAccount(kind: .bilibili, title: L10n.text("Bilibili"), summary: bilibili.summary, signedIn: bilibili.signedIn),
                LibraryAccount(kind: .douyin, title: L10n.text("Douyin"), summary: douyin.summary, signedIn: douyin.signedIn)]
            + SourceSignIn.all.map { signIn in
                let account = SourceAccount.load(signIn.id)
                return LibraryAccount(kind: .source(signIn), title: signIn.name, summary: account.summary, signedIn: account.signedIn)
            }
    }
    @MainActor @ViewBuilder var page: some View {
        switch kind {
        case .bilibili: BilibiliAccountView(opensSource: true)
        case .douyin: DouyinAccountView()
        case .source(let signIn): SourceAccountView(signIn: signIn)
        }
    }
}

extension CloudProvider {
    /// Forgets the drive's sign-in, and the copy a plugin kept of it, then restarts plugin sessions.
    /// Throws when the accounts can't be read or the cleared ones can't be saved: reading them as
    /// empty and saving that would forget every other drive too, and a failed save left the
    /// sign-in in place while the page closed as if it were gone.
    @MainActor static func signOut(_ provider: CloudProvider) throws {
        var accounts = try CloudDriveAccounts.loadForChange()
        provider.clear(&accounts)
        try accounts.save()
        EmbeddedJarHost.forgetPluginSignIns(provider.pluginFiles)
        #if os(macOS)
        // The Mac's plugin hosts keep sessions with the old sign-in; elsewhere plugins read it on their next request.
        Task {
            await LocalJarHost.shared.reloadCloudAccounts()
            await EmbeddedJarHost.shared.reloadCloudAccounts()
        }
        #endif
    }
}

// MARK: Metrics

/// The text styles at their iPhone and iPad sizes everywhere: the Mac's own run about a fifth smaller, which left its
/// cards with tiny type and empty space.
enum LibraryFont {
    #if os(macOS)
    static let title2 = Font.system(size: 22, weight: .bold)
    static let title3 = Font.system(size: 20, weight: .semibold)
    static let headline = Font.system(size: 16, weight: .semibold)
    static let body = Font.system(size: 15)
    static let callout = Font.system(size: 14)
    static let subheadline = Font.system(size: 14)
    static let footnote = Font.system(size: 12.5)
    static let caption = Font.system(size: 12)
    #else
    static let title2 = Font.title2, title3 = Font.title3, headline = Font.headline, body = Font.body
    static let callout = Font.callout, subheadline = Font.subheadline, footnote = Font.footnote, caption = Font.caption
    #endif
}

enum LibraryMetrics {
    #if os(tvOS)
    static let sectionSpacing: CGFloat = 64, gridSpacing: CGFloat = 40, chipSpacing: CGFloat = 16
    static let heroRadius: CGFloat = 48, cardRadius: CGFloat = 32, padding: CGFloat = 30
    static let icon: CGFloat = 80, tileIcon: CGFloat = 64, rowIcon: CGFloat = 60, stack: CGFloat = 44
    static let cardMin: CGFloat = 520, tileMin: CGFloat = 300, rowMin: CGFloat = 520
    static let heroNumber: CGFloat = 112, heroIcon: CGFloat = 96
    #else
    static let sectionSpacing: CGFloat = 30, gridSpacing: CGFloat = 12, chipSpacing: CGFloat = 6
    static let heroRadius: CGFloat = 28, cardRadius: CGFloat = 22, padding: CGFloat = 16
    static let icon: CGFloat = 46, tileIcon: CGFloat = 34, rowIcon: CGFloat = 34, stack: CGFloat = 26
    #if os(macOS)
    // A window narrower than the iPad's column would squeeze three cards to truncated counts; two fit instead.
    static let cardMin: CGFloat = 380, tileMin: CGFloat = 190, rowMin: CGFloat = 300
    #else
    // A subscription card's counts and switch don't shrink below about 360 pt: at 300 a foldable's unfolded width
    // (~700 pt) fit two columns narrower than the cards, so they overlapped and the switch was cut off (#8005).
    static let cardMin: CGFloat = 360, tileMin: CGFloat = 160, rowMin: CGFloat = 300
    #endif
    static let heroNumber: CGFloat = 54, heroIcon: CGFloat = 46
    #endif
}

/// The library's grids: as many columns of at least `minimum` as fit, each item at the top of its row, as an adaptive
/// `LazyVGrid` lays them out, but every item is measured. The page is one scroll view with a grid in each section, and
/// lazy grids there only guessed the height of the rows off screen: as rows came into view, or were measured again when
/// the app came back from the background, the guesses changed under the scrolled offset, so the page jumped back to
/// Cloud Drives or partway up (#6300, #6599), and a fast scroll to the end could keep re-measuring until the app froze
/// (#6617, #6465). These grids hold a few dozen rows at most, so laying them all out costs little.
struct LibraryGrid: SwiftUI.Layout {
    let minimum: CGFloat
    var spacing: CGFloat = LibraryMetrics.gridSpacing

    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
        let count = max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
        return (count, max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count)))
    }

    /// Each row's height: its tallest item at the column's width.
    private func rows(_ subviews: LayoutSubviews, count: Int, column: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: count).map { start in
            subviews[start..<min(start + count, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimum
        let (count, column) = columns(width)
        let heights = rows(subviews, count: count, column: column)
        return CGSize(width: width, height: heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let (count, column) = columns(bounds.width)
        let proposed = ProposedViewSize(width: column, height: nil)
        var y = bounds.minY
        for (row, height) in rows(subviews, count: count, column: column).enumerated() {
            for index in row * count..<min(row * count + count, subviews.count) {
                // Top of the row, centred in its column, as `GridItem(alignment: .top)` places an item.
                let x = bounds.minX + CGFloat(index - row * count) * (column + spacing) + column / 2
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .top, proposal: proposed)
            }
            y += height + spacing
        }
    }

    // The items' own alignment guides don't matter to the page, and working them out placed every item again each time
    // the page around the grid was laid out.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }
}

/// A card in the Subscriptions section: a group the app makes (Pinned, Recommended, the viewer's own), or a subscription.
private enum SubscriptionsItem: Identifiable {
    case collection(SourceGroup)
    case subscription(SubscriptionEntry)
    var id: String {
        switch self {
        case .collection(let group): "group." + group.id
        case .subscription(let entry): "subscription." + entry.address
        }
    }
}

/// The subscriptions' grid: laid out as `LibraryGrid` lays out its items, but only the cards near what the scroll view
/// shows are built. With hundreds of subscriptions, building and measuring every card took seconds of the main thread
/// whenever the page opened or the store changed, and the page's memory grew by about a megabyte a card, until the
/// system stopped the app (#7868, #7867, #7856).
///
/// It isn't a lazy grid: a lazy grid guesses the height of the rows it hasn't built from the ones it has, and those
/// guesses changed under the scrolled offset when the app came back from the background, so the page jumped back to
/// Cloud Drives or partway up (#6300, #6599). Here every card's height, once measured, is kept by the grid itself,
/// whatever happens to the views; a card not built yet counts as tall as the built cards like it.
struct LibraryLazyGrid<Item: Identifiable, Card: View>: View where Item.ID: Hashable {
    let items: [Item]
    let minimum: CGFloat
    /// Cards of one kind lay out alike (a loaded subscription, one with a problem under its time…): a card not measured
    /// yet counts as tall as the measured cards of its kind.
    let kind: (Item) -> Int
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        // Worked out here, once for the items, not each time scrolling builds other cards. A new revision each time the
        // page hands the grid its cards: only then can a card already built have changed.
        LibraryLazyGridCards(items: items, ids: items.map { AnyHashable($0.id) }, kinds: items.map(kind), minimum: minimum,
                             revision: LibraryGridRevision(), card: card)
    }
}

private struct LibraryLazyGridCards<Item: Identifiable, Card: View>: View where Item.ID: Hashable {
    let items: [Item]
    let ids: [AnyHashable]
    let kinds: [Int]
    let minimum: CGFloat
    let revision: LibraryGridRevision
    let card: (Item) -> Card
    @State private var heights = LibraryGridHeights()
    /// The items built: the ones on screen and a screenful either side.
    @State private var built = 0..<LibraryGridHeights.firstBuilt
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let range = built.clamped(to: 0..<items.count)
        LibraryLazyGridLayout(minimum: minimum, ids: ids, kinds: kinds, heights: heights, typeSize: typeSize) {
            ForEach(Array(items[range].enumerated()), id: \.element.id) { offset, item in
                LibraryLazyGridCard(revision: revision) { card(item) }
                    .equatable()
                    .layoutValue(key: LibraryGridSlot.self, value: range.lowerBound + offset)
            }
        }
        // What the scroll view shows of the grid, in the grid's own space; its height too, which changes as cards are
        // measured.
        .onGeometryChange(for: LibraryGridViewport.self) { proxy in
            LibraryGridViewport(shown: proxy.bounds(of: .scrollView) ?? .null, height: proxy.size.height)
        } action: { viewport in
            let next = heights.items(near: viewport.shown, count: items.count)
            if next != built { built = next }
        }
    }
}

/// One handing of the cards to `LibraryLazyGrid` by the page.
final class LibraryGridRevision: Sendable {}

/// A card of `LibraryLazyGrid`, made again only when the page hands the grid its cards again. Each row that scrolls
/// into range draws the grid again, and without this every card already built (a few screenfuls) was made and compared
/// again with it.
private struct LibraryLazyGridCard<Card: View>: View, Equatable {
    let revision: LibraryGridRevision
    @ViewBuilder let card: () -> Card

    nonisolated static func == (a: Self, b: Self) -> Bool { a.revision === b.revision }

    var body: some View { card() }
}

private struct LibraryGridViewport: Equatable {
    var shown: CGRect
    var height: CGFloat
}

/// Which item of the grid a built card is.
private struct LibraryGridSlot: LayoutValueKey {
    static let defaultValue = -1
}

/// `LibraryGrid`'s columns and rows, for the items `LibraryLazyGrid` built; the rest take the room their heights say.
private struct LibraryLazyGridLayout: SwiftUI.Layout {
    let minimum: CGFloat
    var spacing: CGFloat = LibraryMetrics.gridSpacing
    let ids: [AnyHashable]
    let kinds: [Int]
    let heights: LibraryGridHeights
    let typeSize: DynamicTypeSize

    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
        let count = max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
        return (count, max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count)))
    }

    struct Rows {
        var tops: [CGFloat] = []
        var count = 1
        var column: CGFloat = 0
    }

    /// Measures the built cards, then works out each row's top from every card's height.
    private func rows(_ subviews: LayoutSubviews, width: CGFloat) -> Rows {
        let (count, column) = columns(width)
        let proposal = ProposedViewSize(width: column, height: nil)
        let built = subviews.map { (index: $0[LibraryGridSlot.self], height: $0.sizeThatFits(proposal).height) }
        let items = heights.heights(ids: ids, kinds: kinds, context: [column, CGFloat(DynamicTypeSize.allCases.firstIndex(of: typeSize) ?? 0)],
                                    built: built)
        var tops: [CGFloat] = [0]
        tops.reserveCapacity(items.count / count + 2)
        var y: CGFloat = 0
        for start in stride(from: 0, to: items.count, by: count) {
            var tallest: CGFloat = 0
            for index in start..<min(start + count, items.count) { tallest = max(tallest, items[index]) }
            y += tallest + spacing
            tops.append(y)
        }
        return Rows(tops: tops, count: count, column: column)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimum
        let tops = rows(subviews, width: width).tops
        return CGSize(width: width, height: max(0, (tops.last ?? 0) - (tops.count > 1 ? spacing : 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let rows = rows(subviews, width: bounds.width)
        heights.remember(tops: rows.tops, columns: rows.count)
        for subview in subviews {
            let index = subview[LibraryGridSlot.self]
            let row = index / rows.count
            guard index >= 0, row + 1 < rows.tops.count else { continue }
            // The row's height: a card shorter than its neighbour fills it.
            let proposed = ProposedViewSize(width: rows.column, height: rows.tops[row + 1] - rows.tops[row] - spacing)
            // Top of the row, centred in its column, as `LibraryGrid` places an item.
            let x = bounds.minX + CGFloat(index % rows.count) * (rows.column + spacing) + rows.column / 2
            subview.place(at: CGPoint(x: x, y: bounds.minY + rows.tops[row]), anchor: .top, proposal: proposed)
        }
    }

    // The cards' own alignment guides don't matter to the page, and working them out placed every card again.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }
}

#if !os(tvOS)
/// A subscription card's switch. The page builds every card again whenever the store changes, and a switch built
/// there came with a new binding each time, so SwiftUI updated the system switch of every card on the page at once: with
/// hundreds of subscriptions the page stalled and a tap on a switch took seconds to answer (#7701, #7633). As its own
/// view it is updated only when its subscription or the import state changes.
private struct SubscriptionSwitch: View, Equatable {
    let entry: SubscriptionEntry
    let disabled: Bool
    @Environment(Store.self) private var store

    nonisolated static func == (a: Self, b: Self) -> Bool { a.entry == b.entry && a.disabled == b.disabled }

    var body: some View {
        Toggle(entry.title, isOn: Binding(get: { entry.enabled }, set: { on in Task { await store.setSubscription(entry, enabled: on) } }))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(.green)
            .disabled(disabled)
            .accessibilityIdentifier("sources.subscription.switch." + entry.title)
    }
}
#endif

#if os(iOS)
/// The card's swipe to turn it on or off, updated only when its subscription changes, as `SubscriptionSwitch`.
private struct SubscriptionSwipe: View, Equatable {
    let entry: SubscriptionEntry
    @Environment(Store.self) private var store

    nonisolated static func == (a: Self, b: Self) -> Bool { a.entry == b.entry }

    var body: some View { SwipeToToggle { Task { await store.setSubscription(entry, enabled: !entry.enabled) } } }
}
#endif

/// A menu's items, made when the menu is about to show rather than each time the view that has the menu is drawn.
struct DeferredMenuItems<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

// MARK: Overview

/// A part of the library on a page of its own, pushed from the overview on iPhone, iPad and Mac. The raw values are
/// `LibraryFilter`'s, so `store.sourcesAnchor` names a page as it named a chip, and `-qaScrollTo`'s.
enum SourcesPage: String, CaseIterable, Identifiable, Hashable {
    case subscriptions, off, drives, local, accounts, live, music, manga, novels, rss, layouts, manage
    var id: String { rawValue }
    var title: String {
        switch self {
        case .subscriptions: L10n.text("Subscriptions")
        case .off: L10n.text("Turned Off")
        case .drives: L10n.text("Cloud Drives")
        case .local: L10n.text("Local Files")
        case .accounts: L10n.text("Accounts")
        case .live: L10n.text("Live TV")
        case .music: L10n.text("Music")
        case .manga: L10n.text("Manga")
        case .novels: L10n.text("Novels")
        case .rss: L10n.text("RSS")
        case .layouts: L10n.text("Layouts")
        case .manage: L10n.text("Manage")
        }
    }
    /// The tile's Kubai artwork on the overview (Assets.xcassets/Kubai), in the colour of the tile's wash.
    var icon: String {
        switch self {
        case .subscriptions: "k-rss-orange"
        case .off: "k-pause-orange"
        case .drives: "k-cloud-blue"
        case .local: "k-folder-blue"
        case .accounts: "k-user-round-indigo"
        case .live: "k-radio-tower-red"
        case .music: "k-music-pink"
        case .manga: "k-book-open-orange"
        case .novels: "k-book-green"
        case .rss: "k-rss-orange"
        case .layouts: "k-panel-bottom-teal"
        case .manage: "k-sliders-indigo"
        }
    }
    /// The colour of the tile's wash and glow: its own, so the tiles read apart at a glance. Fixed, not the colour theme's.
    var tint: Color {
        switch self {
        case .subscriptions, .rss: Color(red: 0.97, green: 0.42, blue: 0.24)
        case .off, .manage: .gray
        case .drives: Color(red: 0.24, green: 0.60, blue: 0.97)
        case .local, .layouts: Color(red: 0.16, green: 0.68, blue: 0.68)
        case .accounts: Color(red: 0.60, green: 0.42, blue: 0.94)
        case .live: Color(red: 0.94, green: 0.31, blue: 0.33)
        case .music: Color(red: 0.95, green: 0.36, blue: 0.60)
        case .manga: Color(red: 0.98, green: 0.58, blue: 0.20)
        case .novels: Color(red: 0.32, green: 0.70, blue: 0.46)
        }
    }
    /// All Sources' tile, which opens the sources list rather than a page here.
    static let allSourcesTint = Color(red: 0.40, green: 0.40, blue: 0.95)
}

#if !os(tvOS)
/// A tile under the overview's Library heading: All Sources, or a page of the library. The viewer's order and the tiles
/// they hid are kept as a category row's are (`TabLayout`): per profile, in backups and in iCloud (#9428).
private enum LibraryTileKind: Hashable, Identifiable {
    case all, page(SourcesPage)

    @MainActor static let scope = PinnedTabs.scope(kind: "library", owner: "tiles")
    /// Every tile there can be, as the overview orders them.
    static let every: [Self] = [.all] + ([.drives, .local, .accounts, .live, .music, .manga, .novels, .rss, .layouts] as [SourcesPage]).map { .page($0) }

    var id: String {
        switch self {
        case .all: "all"
        case .page(let page): page.rawValue
        }
    }
    var title: String {
        switch self {
        case .all: L10n.text("All Sources")
        case .page(let page): page.title
        }
    }

    @MainActor static func arranged(_ layout: TabLayout) -> [Self] { layout.arrange(every, scope: scope, id: \.id) }
    @MainActor func isHidden(_ layout: TabLayout) -> Bool { layout.isHidden(scope: Self.scope, id: id) }
}

/// Edit by the Library heading: each tile's switch, in order. A tile moves by dragging, or from its menu, as a shelf does
/// in Discover's Edit Layout.
private struct LibraryTilesEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The tiles with something to show now; the others keep their places unseen.
    let there: [String]

    var body: some View {
        let layout = store.tabLayout
        let all = LibraryTileKind.arranged(layout), row = all.map(\.id)
        let kinds = all.filter { there.contains($0.id) }, ids = kinds.map(\.id)
        let save: ([String]) -> Void = { layout.saveOrder(scope: LibraryTileKind.scope, ids: $0, among: row) }
        NavigationStack {
            List {
                Section {
                    ForEach(kinds) { kind in
                        Toggle(kind.title, isOn: Binding(get: { !kind.isHidden(layout) }, set: {
                            layout.setHidden(scope: LibraryTileKind.scope, id: kind.id, !$0, current: row)
                        }))
                        .settingsSwitch()
                        .accessibilityIdentifier("sources.library.edit." + kind.id)
                        .contextMenu {
                            Button { save(RowOrder.step(ids, kind.id, by: -1)) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
                                .disabled(ids.first == kind.id)
                            Button { save(RowOrder.step(ids, kind.id, by: 1)) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
                                .disabled(ids.last == kind.id)
                        }
                    }
                    .onMove { save(RowOrder.move(ids, fromOffsets: $0, toOffset: $1)) }
                }
                Section {
                    Button(L10n.text("Restore Defaults")) { withAnimation(.smooth) { layout.reset(scope: LibraryTileKind.scope) } }
                        .disabled(!layout.hasOrder(scope: LibraryTileKind.scope))
                        .accessibilityIdentifier("sources.library.edit.reset")
                }
            }
            #if os(iOS)
            // The drag handles from the start: this page is only for arranging.
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle(L10n.text("Library"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 340, idealWidth: 420, minHeight: 420, idealHeight: 520)
        #endif
    }
}
#endif

extension EnvironmentValues {
    /// A library section shown on a page of its own, whose navigation title names it (`LibrarySection`).
    @Entry var librarySectionOwnsPage = false
    /// The overview on an iPad's full width or a Mac window: larger covers and tiles.
    @Entry var overviewRoomy = false
}

#if !os(tvOS)
enum OverviewMetrics {
    /// The column the overview keeps to on a wide iPad or Mac window: four tiles across at most.
    static let width: CGFloat = 980
    static let gap: CGFloat = 16
    /// Above each section's heading, beyond `gap`.
    static let sectionGap: CGFloat = 14
    static let inset: CGFloat = 14
    static let icon: CGFloat = 30
    static let rowHeight: CGFloat = 52
    static let heading = LibraryFont.title3.weight(.bold)
    static let headerRadius: CGFloat = 24
    static let coverRadius: CGFloat = 18
    static let tileRadius: CGFloat = 20
    static let shelfSpacing: CGFloat = 12
    static let tileSpacing: CGFloat = 12
    static func cover(roomy: Bool, textScale: CGFloat) -> CGSize {
        CGSize(width: roomy ? 212 : 168, height: (roomy ? 140 : 112) * max(1, textScale))
    }
    /// Two across on a phone, three on an iPad held upright, four in a wide window.
    static func tileMin(roomy: Bool) -> CGFloat { roomy ? 206 : 150 }
    static func tileHeight(roomy: Bool) -> CGFloat { roomy ? 128 : 116 }
    static func tileIcon(roomy: Bool) -> CGFloat { roomy ? 48 : 44 }
}

/// The overview's header card, in place of the hero: the number of sources, how many subscriptions bring them, whether
/// they answer (a way into Check Sources when some don't), and Browse and Refresh All. With nothing added yet it invites
/// the first source instead. The sources not answering are counted here, not in the page: every answer a source gives can
/// change that count, and read by the page it rebuilt the whole page each time (#4481). Its background is drawn once.
private struct OverviewHeader: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.overviewRoomy) private var roomy
    let sites: [Site]
    let subscriptionCount: Int
    let importing: Bool
    let browse: () -> Void
    let refresh: (() -> Void)?
    let add: () -> Void

    /// The big number: sources, or for a library of live playlists alone, its subscriptions. Nil for an empty library.
    private var headline: (count: Int, unit: String)? {
        if !sites.isEmpty { return (sites.count, L10n.text(sites.count == 1 ? "source" : "sources")) }
        if subscriptionCount > 0 { return (subscriptionCount, L10n.text(subscriptionCount == 1 ? "subscription" : "subscriptions")) }
        return nil
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OverviewMetrics.headerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: roomy ? 20 : 18) {
            if let headline {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top, spacing: 12) {
                        Text(headline.count.formatted())
                            .font(.system(size: roomy ? 56 : 48, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Spacer(minLength: 0)
                        status.padding(.top, 6).animation(.smooth(duration: 0.2), value: importing)
                    }
                    // Under the number, the card's whole width: the pill beside the number would cut it short.
                    Text(subtitle(unit: headline.unit))
                        .font(LibraryFont.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(2)
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.text("Add Your First Source")).font(LibraryFont.title2.weight(.bold))
                        Text(L10n.text("Paste a TVBox subscription or an M3U playlist, or connect a cloud drive."))
                            .font(LibraryFont.subheadline).foregroundStyle(.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    status
                }
            }
            HStack(spacing: 10) {
                if headline == nil {
                    glassButton(L10n.text("Add a Source"), symbol: "plus", id: "sources.hero.add", action: add)
                } else {
                    if !sites.isEmpty {
                        glassButton(L10n.text("Browse"), symbol: "square.grid.2x2", id: "sources.browseAll", action: browse)
                    }
                }
                if let refresh {
                    glassButton(L10n.text("Refresh All"), symbol: "arrow.clockwise", id: "sources.header.refreshAll", action: refresh)
                        .disabled(importing)
                }
            }
        }
        .padding(roomy ? 24 : 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background { HeaderCanvas(dark: scheme == .dark) }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(scheme == .dark ? 0.12 : 0.22), lineWidth: 1) }
        .shadow(color: Color(red: 0.16, green: 0.12, blue: 0.46).opacity(scheme == .dark ? 0.5 : 0.22), radius: 22, y: 12)
        // Glass and the secondary styles on it as on any dark surface, in Light Mode too.
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sources.summary")
    }

    /// "sources · 18 subscriptions"
    private func subtitle(unit: String) -> String {
        guard !sites.isEmpty, subscriptionCount > 0 else { return unit }
        return unit + " · " + (subscriptionCount == 1 ? L10n.text("1 subscription") : L10n.text("%lld subscriptions", subscriptionCount))
    }

    /// Updating while an import runs; else whether the sources answer, with a way into Check Sources when some don't.
    @ViewBuilder private var status: some View {
        if importing {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small).tint(.white)
                Text(L10n.text("Updating…"))
            }
            .modifier(HeaderPill())
        } else if !sites.isEmpty {
            let unavailable = sites.filter(store.isFailing).count
            if unavailable > 0 {
                RouteLink { SourceCheckView() } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Brand.amber).frame(width: 7, height: 7)
                        Text(L10n.text("%lld not responding", unavailable))
                        Image(systemName: "chevron.right").font(LibraryFont.caption.weight(.bold)).opacity(0.7)
                    }
                    .modifier(HeaderPill())
                }
                .buttonStyle(OverviewPressStyle())
                .accessibilityIdentifier("sources.health")
            } else {
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(L10n.text("All responding"))
                }
                .modifier(HeaderPill())
                .accessibilityIdentifier("sources.health")
            }
        }
    }

    private func glassButton(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(LibraryFont.subheadline.weight(.semibold))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 16).frame(height: 38)
                .glassSurface(.regular.tint(.white.opacity(0.12)).interactive(), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(OverviewPressStyle())
        .accessibilityIdentifier(id)
        #if os(macOS)
        .help(title)
        #endif
    }
}

/// A small frosted capsule on the header card.
private struct HeaderPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(LibraryFont.caption.weight(.semibold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 10).frame(height: 28)
            .glassSurface(.regular.tint(.white.opacity(0.08)), in: Capsule())
    }
}

/// The header card's fill: deep indigo into violet and teal, lit from two corners like the app icon's glow, with a sheen
/// across the top and a soft vignette. Brighter in Light Mode, deeper in Dark; white type reads on both. Static.
private struct HeaderCanvas: View {
    let dark: Bool
    var body: some View {
        ZStack {
            LinearGradient(colors: dark
                           ? [Color(red: 0.10, green: 0.11, blue: 0.34), Color(red: 0.21, green: 0.11, blue: 0.42), Color(red: 0.04, green: 0.25, blue: 0.33)]
                           : [Color(red: 0.25, green: 0.28, blue: 0.76), Color(red: 0.44, green: 0.29, blue: 0.80), Color(red: 0.10, green: 0.50, blue: 0.60)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.62, green: 0.42, blue: 1.0).opacity(dark ? 0.50 : 0.55), .clear],
                           center: UnitPoint(x: 0.92, y: 0.0), startRadius: 0, endRadius: 340)
            RadialGradient(colors: [Color(red: 0.20, green: 0.80, blue: 0.85).opacity(dark ? 0.38 : 0.45), .clear],
                           center: UnitPoint(x: 0.0, y: 1.05), startRadius: 0, endRadius: 320)
            LinearGradient(colors: [.white.opacity(dark ? 0.08 : 0.14), .clear], startPoint: .top, endPoint: .center)
            // Faint rings off the top corner, like ripples from the light.
            GeometryReader { proxy in
                let side = max(proxy.size.width, proxy.size.height)
                ZStack {
                    ForEach(1..<5) { ring in
                        Circle().stroke(.white.opacity(0.11 - Double(ring) * 0.02), lineWidth: 1)
                            .frame(width: side * 0.34 * Double(ring), height: side * 0.34 * Double(ring))
                    }
                }
                .position(x: proxy.size.width * 0.94, y: proxy.size.height * 0.02)
            }
            .allowsHitTesting(false)
            RadialGradient(colors: [.clear, .black.opacity(dark ? 0.32 : 0.16)], center: .center, startRadius: 140, endRadius: 560)
        }
    }
}

/// A subscription's cover on the shelf: a two-colour gradient of its own (from its address, the same on every launch and
/// device), its first letter large and faint as texture, and its title and health in white at the bottom. One that's off
/// is greyed, dimmed and tagged Off.
private struct SubscriptionCover: View {
    @Environment(Store.self) private var store
    let entry: SubscriptionEntry
    let sites: [Site]
    let size: CGSize
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OverviewMetrics.coverRadius, style: .continuous)
        let copy = store.documents[entry.address]
        let (dot, status, problem) = SubscriptionStatus.of(entry, copy: copy, failing: sites.filter(store.isFailing).count, store: store)
        // "83 sources · Updated 11 min. ago"; a problem on its own, so it isn't cut off.
        let detail = copy == nil || problem ? status : SubscriptionText.counts(copy) + " · " + status
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: CoverPalette.colors(for: entry.address), startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(monogram)
                .font(.system(size: size.height * 0.92, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: size.height * 0.06, y: -size.height * 0.18)
                .accessibilityHidden(true)
            LinearGradient(colors: [.clear, .black.opacity(0.34)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if !entry.enabled {
                        Text(L10n.text("Off"))
                            .font(LibraryFont.caption.weight(.bold))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .padding(.horizontal, 8).frame(minHeight: 20)
                            .background(.black.opacity(0.32), in: Capsule())
                    }
                    if let format = entry.fileFormat {
                        SubscriptionFileBadge(format: format, fill: .black.opacity(0.32))
                    }
                }
                .padding([.horizontal, .top], 10)
                Spacer(minLength: 0)
                Text(entry.title)
                    .font(LibraryFont.subheadline.weight(.semibold))
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .padding(.horizontal, 12)
                HStack(spacing: 5) {
                    Circle().fill(dot).frame(width: 6, height: 6)
                    Text(detail).lineLimit(1)
                }
                .font(LibraryFont.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.84))
                .padding([.horizontal, .bottom], 12)
            }
            .foregroundStyle(.white)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
        .saturation(entry.enabled ? 1 : 0)
        .opacity(entry.enabled ? 1 : 0.6)
        .growsIntoPage(cornerRadius: OverviewMetrics.coverRadius, panel: false)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        #if os(iOS)
        .contentShape(.contextMenuPreview, shape)
        #endif
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }

    /// Its first letter or character, as texture.
    private var monogram: String {
        entry.title.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "·"
    }
}

/// A cover's two colours, from a stable hash of the subscription's address: one of a set of calm hues (no muddy
/// yellow-greens, nothing neon), nudged a little so neighbours differ, running from a lighter tone to a deeper one.
enum CoverPalette {
    private static let hues: [Double] = [0.58, 0.62, 0.67, 0.72, 0.78, 0.84, 0.92, 0.97, 0.03, 0.07, 0.42, 0.47, 0.52, 0.36]
    static func colors(for key: String) -> [Color] {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        let base = hues[Int(hash % UInt64(hues.count))]
        let nudge = (Double((hash >> 16) % 21) - 10) / 1000
        let hue = (base + nudge + 1).truncatingRemainder(dividingBy: 1)
        let deep = (hue + 0.06).truncatingRemainder(dividingBy: 1)
        return [Color(hue: hue, saturation: 0.48, brightness: 0.72), Color(hue: deep, saturation: 0.62, brightness: 0.42)]
    }
}

/// A part of the library as a tile: its Kubai artwork on the page's plain panel, its name and a count. A fixed height, so
/// the grid never jumps.
private struct LibraryTile: View {
    @Environment(\.overviewRoomy) private var roomy
    let symbol: String
    /// The part's colour; the tile itself stays plain (owner, 12-20: the washes were too colourful).
    let tint: Color
    let title: String
    var value: String? = nil
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OverviewMetrics.tileRadius, style: .continuous)
        let icon = OverviewMetrics.tileIcon(roomy: roomy)
        VStack(alignment: .leading, spacing: 0) {
            GlyphTile(symbol: symbol, tint: .primary, size: icon)
            Spacer(minLength: 6)
            Text(title).font(LibraryFont.headline).foregroundStyle(.primary).lineLimit(1)
            Text(value ?? " ").font(LibraryFont.footnote).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: OverviewMetrics.tileHeight(roomy: roomy), alignment: .topLeading)
        // The page's plain panel: the Kubai artwork carries the colour, as on the Manage row under the tiles.
        .background { LibrarySurface(tint: .clear, focused: false, radius: OverviewMetrics.tileRadius) }
        .growsIntoPage(cornerRadius: OverviewMetrics.tileRadius)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }
}

/// A row that opens a page: its Kubai artwork, its name, a count and a chevron.
private struct OverviewRow: View {
    let symbol: String
    let title: String
    var value: String? = nil
    var body: some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: symbol, tint: .primary, size: OverviewMetrics.icon)
            Text(title).font(LibraryFont.body).foregroundStyle(.primary).lineLimit(1)
            Spacer(minLength: 8)
            if let value {
                Text(value).font(LibraryFont.subheadline).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            Image(systemName: "chevron.right").font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, OverviewMetrics.inset)
        .frame(minHeight: OverviewMetrics.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A press on a card, tile or button of the overview: it settles in a little and brightens; under the pointer it brightens
/// less, and its artwork moves. Nothing moves otherwise.
private struct OverviewPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PressBody(configuration: configuration) }
    struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .brightness(configuration.isPressed ? 0.05 : hovering ? 0.025 : 0)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .environment(\.iconActive, configuration.isPressed || hovering)
                .animation(.spring(response: 0.28, dampingFraction: 0.78), value: configuration.isPressed)
                .animation(.smooth(duration: 0.2), value: hovering)
                .onHover { hovering = $0 }
                #if os(macOS)
                .pointerStyle(.link)
                #endif
        }
    }
}

/// One hidden switch, measured for every subscription card's or row's room, where each had a hidden switch of its own.
private struct SwitchRoom: ViewModifier {
    @Binding var size: CGSize
    func body(content: Content) -> some View {
        content
            .background {
                Toggle("", isOn: .constant(false)).labelsHidden().toggleStyle(.switch).fixedSize().hidden().accessibilityHidden(true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
                        if new.width > 0, new != size { size = new }
                    }
            }
            .environment(\.subscriptionSwitchSize, size)
    }
}
#endif

// MARK: Hero

/// The library at a glance: how many sources, from how many subscriptions and drives, a fan of their icons, and the
/// three things done most: browse them all, add one, refresh.
/// The Manage row for Check Sources. Its value changes with every answer while a check runs, so it is read in the row's
/// own body: read in the page's, each answer rebuilt the whole Sources page (#4481, #4507).
private struct CheckSourcesRow: View {
    @Environment(Store.self) private var store
    var body: some View {
        LibraryRow(symbol: "k-circle-check-green", tint: .green, title: L10n.text("Check Sources"), value: store.sourceCheckSummary)
    }
}

#if os(tvOS)
private struct LibraryHero: View {
    @Environment(Store.self) private var store
    let sourceCount: Int
    let subscriptionCount: Int
    let liveCount: Int
    let drivesConnected: Int
    /// The sources, to count the ones not responding here rather than in the page: every answer a source gives can change
    /// that count, and read by the page it rebuilt the whole Sources page each time, which jumped where it was scrolled
    /// to while Check Sources ran (#4481, #4507, #4435). Now only the banner redraws.
    let sites: [Site]
    private var unavailable: Int { sites.filter(store.isFailing).count }
    let importing: Bool
    let browse: () -> Void
    let add: () -> Void
    /// Scrolls to a section of the page by its id (`subscriptions`, `live`, `drives`).
    let jump: (String) -> Void
    let refresh: (() -> Void)?
    var body: some View { cardBody }

    /// The dark banner.
    private var cardBody: some View {
        let shape = RoundedRectangle(cornerRadius: LibraryMetrics.heroRadius, style: .continuous)
        return
        VStack(alignment: .leading, spacing: spacing) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("Your Library").uppercased())
                        .font(eyebrowFont).tracking(1.2).foregroundStyle(.white.opacity(0.7))
                    if let headline {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(headline.count)")
                                .font(.system(size: LibraryMetrics.heroNumber, weight: .bold, design: .rounded))
                                .monospacedDigit().contentTransition(.numericText())
                            Text(headline.unit).font(titleFont).opacity(0.85).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(.white)
                    } else {
                        Text(L10n.text("Add Your First Source")).font(titleFont).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !summary.isEmpty {
                        Text(summary).font(summaryFont).foregroundStyle(.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if unavailable > 0 {
                Label(L10n.text("%lld not responding lately", unavailable), systemImage: "exclamationmark.triangle.fill")
                    .font(eyebrowFont).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Brand.amber.opacity(0.35), in: Capsule())
            }
            actions
        }
        .padding(LibraryMetrics.padding + 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { HeroCanvas(shape: shape) }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
        .shadow(color: Color(red: 0.12, green: 0.16, blue: 0.42).opacity(0.28), radius: 24, y: 12)
        .environment(\.colorScheme, .dark)
        .tvFocusSection()
    }

    /// The big number: sources, or for a library of live playlists alone, its subscriptions. Nil for an empty library.
    private var headline: (count: Int, unit: String)? {
        if sourceCount > 0 { return (sourceCount, L10n.text(sourceCount == 1 ? "source" : "sources")) }
        if subscriptionCount > 0 { return (subscriptionCount, L10n.text(subscriptionCount == 1 ? "subscription" : "subscriptions")) }
        return nil
    }

    private var summary: String {
        guard sourceCount > 0 || subscriptionCount > 0 || drivesConnected > 0 else {
            return L10n.text("Paste a TVBox subscription or an M3U playlist, or connect a cloud drive.")
        }
        var parts: [String] = []
        if sourceCount > 0 {
            parts.append(subscriptionCount == 1 ? L10n.text("1 subscription") : L10n.text("%lld subscriptions", subscriptionCount))
        }
        if liveCount > 0 { parts.append(L10n.text("%lld live playlists", liveCount)) }
        if drivesConnected > 0 { parts.append(drivesConnected == 1 ? L10n.text("1 drive connected") : L10n.text("%lld drives connected", drivesConnected)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: actionSpacing) {
            if sourceCount > 0 {
                Button(action: browse) {
                    Label(L10n.text("Browse All Sources"), systemImage: "square.grid.2x2.fill").lineLimit(1)
                        #if !os(tvOS)
                        .frame(maxWidth: 320)
                        #endif
                }
                .modifier(HeroButton(prominent: true))
                .accessibilityIdentifier("sources.browseAll")
                // Beside Browse, Add is a round + like Refresh, so Browse keeps its whole name on a phone.
                Button(action: add) {
                    Image(systemName: "plus").frame(width: iconButton, height: iconButton)
                }
                .modifier(HeroButton(prominent: false, circle: true))
                .accessibilityLabel(L10n.text("Add a Source"))
                .accessibilityIdentifier("sources.hero.add")
                #if os(macOS)
                .help(L10n.text("Add a Source"))
                #endif
            } else {
                Button(action: add) { Label(L10n.text("Add a Source"), systemImage: "plus").lineLimit(1) }
                    .modifier(HeroButton(prominent: true))
                    .accessibilityIdentifier("sources.hero.add")
                Spacer(minLength: 0)
            }
            if let refresh {
                Button(action: refresh) {
                    ZStack {
                        if importing { ProgressView().tint(.white) } else { Image(systemName: "arrow.clockwise") }
                    }
                    .frame(width: iconButton, height: iconButton)
                }
                .modifier(HeroButton(prominent: false, circle: true))
                .disabled(importing)
                .accessibilityLabel(L10n.text("Refresh All"))
                .accessibilityIdentifier("sources.refreshAll")
                #if os(macOS)
                .help(L10n.text("Refresh All"))
                #endif
            }
        }
    }

    #if os(tvOS)
    private let spacing: CGFloat = 28, iconButton: CGFloat = 36, actionSpacing: CGFloat = 24
    private var eyebrowFont: Font { .system(size: 22, weight: .semibold) }
    private var titleFont: Font { .system(size: 44, weight: .bold) }
    private var summaryFont: Font { .system(size: 26) }
    #elseif os(macOS)
    private let spacing: CGFloat = 18, iconButton: CGFloat = 18, actionSpacing: CGFloat = 10
    private var eyebrowFont: Font { .caption.weight(.semibold) }
    private var titleFont: Font { .title2.weight(.bold) }
    private var summaryFont: Font { .callout }
    #else
    private let spacing: CGFloat = 18, iconButton: CGFloat = 20, actionSpacing: CGFloat = 10
    private var eyebrowFont: Font { .caption.weight(.semibold) }
    private var titleFont: Font { .title2.weight(.bold) }
    private var summaryFont: Font { .subheadline }
    #endif
}

/// The hero's fill: deep indigo lit by the icon's cyan from one corner and a violet from the other, like the
/// app icon's glow; it stays dark in Light Mode too, so its white type always reads.
private struct HeroCanvas<S: Shape>: View {
    let shape: S
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.32), Color(red: 0.06, green: 0.22, blue: 0.36)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.25, green: 0.72, blue: 0.95).opacity(0.55), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Color(red: 0.55, green: 0.36, blue: 0.95).opacity(0.45), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 380)
            // A soft sheen across the top, as light on glass.
            LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top, endPoint: .center)
        }
        .clipShape(shape)
    }
}

/// The hero's buttons: focus turns any of them white.
private struct HeroButton: ViewModifier {
    let prominent: Bool
    var circle = false
    func body(content: Content) -> some View { content.glassPill() }
}
#endif

// MARK: Sections

/// A text button at the end of a library section's header (#6827, #7048).
struct LibraryHeaderButton: Identifiable {
    let title: String
    /// Its accessibility identifier.
    let id: String
    let perform: () -> Void
}

/// A titled part of the library: its name and count, an optional action at the trailing edge, and a note under it.
private struct LibrarySection<Content: View>: View {
    /// Its scroll anchor, `library.<id>`.
    let id: String
    let title: String
    var count: Int? = nil
    var countLabel: String? = nil
    /// A Refresh All button beside the action, on the iPhone and iPad, where the toolbar has none.
    var refresh: (() -> Void)? = nil
    var refreshDisabled = false
    var action: (String, () -> Void)? = nil
    /// A text button at the end of the header: Select, or Select All and Done while selecting (#6827, #7048).
    var headerButtons: [LibraryHeaderButton] = []
    /// A menu at the header's trailing edge, before the text buttons: the Subscriptions section's display sort (#7955).
    var headerMenu: AnyView? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content
    /// On a page of its own (iPhone, iPad and Mac), whose navigation title names the section: only its buttons stay.
    @Environment(\.librarySectionOwnsPage) private var ownsPage
    private var hasButtons: Bool {
        #if os(tvOS)
        false
        #elseif os(iOS)
        refresh != nil || action != nil || !headerButtons.isEmpty || headerMenu != nil
        #else
        action != nil || !headerButtons.isEmpty || headerMenu != nil
        #endif
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            if !ownsPage || hasButtons {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if !ownsPage {
                Text(title).font(titleFont)
                if let countLabel, count ?? 0 > 0 {
                    Text(countLabel).font(countFont).foregroundStyle(.secondary)
                } else if let count, count > 0 {
                    Text("\(count)").font(countFont).monospacedDigit().foregroundStyle(.secondary)
                }
                }
                Spacer(minLength: 0)
                if let headerMenu { headerMenu }
                #if os(iOS)
                if let refresh {
                    Button(action: refresh) { Label(L10n.text("Refresh All"), systemImage: "arrow.clockwise").font(LibraryFont.subheadline.weight(.semibold)) }
                        .buttonStyle(.borderless)
                        .tint(.secondary)
                        .disabled(refreshDisabled)
                        .accessibilityIdentifier("sources.header.refreshAll")
                        .padding(.trailing, 6)
                }
                #endif
                #if !os(tvOS)
                if let action {
                    Button(action: action.1) { Label(action.0, systemImage: "plus").font(LibraryFont.subheadline.weight(.semibold)) }
                        .buttonStyle(.borderless)
                        .tint(.secondary)
                }
                ForEach(headerButtons) { button in
                    Button(action: button.perform) { Text(button.title).font(LibraryFont.subheadline.weight(.semibold)) }
                        .buttonStyle(.borderless)
                        .tint(.secondary)
                        .padding(.leading, 6)
                        .accessibilityIdentifier(button.id)
                }
                #endif
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isHeader)
            }
            content
            if let footer {
                Text(footer).font(footerFont).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
        .tvFocusSection()
        .id("library." + id)
    }
    #if os(tvOS)
    private var titleFont: Font { .system(size: 34, weight: .bold) }
    private var countFont: Font { .system(size: 26, weight: .medium) }
    private var footerFont: Font { .system(size: 22) }
    #else
    private var titleFont: Font { .title3.weight(.bold) }
    private var countFont: Font { .subheadline.weight(.medium) }
    private var footerFont: Font { .footnote }
    #endif
}

/// A card's own surface: glass with a wash of its colour from the top corner. On Apple TV a bright plate under focus.
struct LibrarySurface: View {
    var tint: Color
    var focused: Bool
    var radius: CGFloat = LibraryMetrics.cardRadius
    var strength: Double = 1
    #if os(macOS)
    @Environment(\.cardFlies) private var flies
    #endif
    #if !os(tvOS)
    private func panel(_ shape: RoundedRectangle) -> some View {
        Color.clear.contentPanel(cornerRadius: radius)
            .overlay { shape.strokeBorder(.white.opacity(0.08), lineWidth: 1) }
    }
    #endif
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if os(tvOS)
        ZStack {
            shape.fill(focused ? Color.white : Color.white.opacity(0.07))
        }
        .overlay { shape.strokeBorder(.white.opacity(focused ? 0 : 0.08), lineWidth: 1) }
        #else
        #if os(macOS)
        if flies { Color.clear } else { panel(shape) }
        #else
        panel(shape)
        #endif
        #endif
    }
}

/// Text colours that flip to black on a focused Apple TV plate.
private struct FocusInk {
    let focused: Bool
    var primary: Color { focused ? .black : .primary }
    var secondary: Color { focused ? .black.opacity(0.6) : .secondary }
}

// MARK: Cards

private struct SubscriptionFileBadge: View {
    let format: String
    let fill: Color
    var body: some View {
        Text(format)
            .font(LibraryFont.caption.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.5)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(fill, in: Capsule())
            // Never cut short: "JS…" would read as another type.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityLabel(L10n.text("%@ file", format))
            .accessibilitySortPriority(-1)
    }
}

/// A subscription as one row: a symbol for its kind, its name, what it is and its file, how many sources and live
/// playlists it brings, and a dot that says it's fine (refreshed when), off, failed or has sources that stopped answering.
private struct SubscriptionCard: View {
    @Environment(Store.self) private var store
    @Environment(\.isFocused) private var isFocused
    let entry: SubscriptionEntry
    let sites: [Site]
    /// Whether the card is chosen while its section is selecting (#6827, #7048); nil when it isn't.
    var selection: Bool? = nil
    /// Room at the card's end for the switch laid over it (#5483), in the chevron's place.
    var reservesSwitch = false
    #if !os(tvOS)
    @Environment(\.subscriptionSwitchSize) private var switchSize
    #endif
    var body: some View {
        row
        .padding(.horizontal, LibraryMetrics.padding).padding(.vertical, LibraryMetrics.padding * 0.85)
        // As tall as its row, whatever the card beside it holds.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { LibrarySurface(tint: .clear, focused: focused) }
        .opacity(entry.enabled ? 1 : 0.7)
        .growsIntoPage(cornerRadius: LibraryMetrics.cardRadius)
        .accessibilityElement(children: .combine)
    }

    /// The counts and the time beside each other where both fit whole; on a narrow card (a phone held upright, the switch
    /// at its end) the time goes under the counts instead, where the two were cut to "…" side by side (#7655).
    /// `StatusPlacement` picks which. It was a `ViewThatFits` of the row both ways, so every card was built and measured
    /// twice, each with a hidden switch: a card scrolling in on a long list cost about a frame.
    @ViewBuilder private var row: some View {
        let ink = FocusInk(focused: focused)
        let copy = store.documents[entry.address]
        let live = copy.map { $0.sites.isEmpty && !$0.lives.isEmpty } == true
        HStack(alignment: .center, spacing: 14) {
            #if !os(tvOS)
            if let selection { SelectionMark(selected: selection) }
            #endif
            // Keep the file type under the symbol, in its width, so it takes no room from the name.
            VStack(spacing: 2) {
                GlyphTile(symbol: live ? "k-radio-tower-pink" : "k-clapperboard-indigo",
                          tint: entry.enabled ? (live ? .pink : Brand.indigo) : .secondary, size: LibraryMetrics.icon, bold: true)
                if let format = entry.fileFormat {
                    SubscriptionFileBadge(format: format, fill: ink.primary.opacity(0.16))
                        .foregroundStyle(ink.primary)
                }
            }
            .frame(width: LibraryMetrics.icon)
            StatusPlacement {
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name.title).font(LibraryFont.headline).foregroundStyle(ink.primary)
                            .lineLimit(1).truncationMode(.middle)
                        Text(detail(live: live, loaded: copy != nil)).font(LibraryFont.caption).foregroundStyle(ink.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    // The name and file are cut to fit, so they don't decide where the status goes.
                    .frame(minWidth: 0, idealWidth: 0, alignment: .leading)
                    if let copy, !copy.sites.isEmpty || !copy.lives.isEmpty {
                        HStack(spacing: 12) {
                            if !copy.sites.isEmpty {
                                let visible = copy.sites.filter { !$0.hidden && !store.hiddenSources.contains($0, origin: copy.origin) }.count
                                count(SubscriptionFiling.sourceCountText(visible: visible, total: copy.sites.count), symbol: "l-grid", ink: ink)
                            }
                            if !copy.lives.isEmpty { count(L10n.text("%lld live", copy.lives.count), symbol: "l-radio-tower", ink: ink) }
                            // Here, not beside the name, which a narrow card already cuts.
                            if Incognito.shared.coversSubscription(origin: copy.origin) { UnsavedHistoryMark(color: ink.secondary) }
                        }
                        .font(LibraryFont.caption)
                        .lineLimit(1)
                        .fixedSize()
                    }
                }
                // Beside the text at the end of the card, before its chevron, or under the counts: what's wrong first,
                // then when the list was last fetched, so a problem never hides the time. Each line is whole.
                status(copy: copy, ink: ink)
            }
            // Over the symbol and the switch, so neither the name nor the time is cut to its first and last glyph on a
            // narrow card (a phone with large text, #4606).
            .layoutPriority(1)
            #if !os(tvOS)
            if reservesSwitch {
                // The switch's own size, so the one laid over the card lines up with this room exactly.
                Color.clear.frame(width: switchSize.width, height: switchSize.height)
            } else if selection == nil {
                Image(systemName: "chevron.right").font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            #endif
        }
    }

    #if os(tvOS)
    private var focused: Bool { isFocused }
    #else
    private let focused = false
    #endif

    /// Its own name if it has one, else where it lives; the file goes on the line under it.
    private var name: (title: String, file: String?) {
        let title = entry.title
        guard entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let split = title.range(of: " · ", options: .backwards) else { return (title, nil) }
        return (String(title[..<split.lowerBound]), String(title[split.upperBound...]))
    }

    /// What kind of list it is, and its file (or, for a named one, where it lives).
    private func detail(live: Bool, loaded: Bool) -> String {
        var parts: [String] = entry.note.isEmpty ? [] : [entry.note]
        if ImportedFiles.isImported(entry.address) {
            return (parts + [L10n.text("Added from a file")]).joined(separator: " · ")
        }
        if loaded {
            parts.append(live ? L10n.text("Live playlist")
                : SubscriptionFiling.isTelegramChannel(store.documents[entry.address]) ? L10n.text("Telegram channel") : L10n.text("TVBox subscription"))
        }
        if let file = name.file { parts.append(file) } else if let host = URL(string: entry.address)?.host() { parts.append(host) }
        return parts.joined(separator: " · ")
    }

    private func count(_ text: String, symbol: String, ink: FocusInk) -> some View {
        Label { Text(text) } icon: { LineIcon(name: symbol, size: 13) }
            .labelStyle(.titleAndIcon)
            .fontWeight(.medium)
            .foregroundStyle(ink.primary.opacity(0.8))
    }

    /// A coloured dot and a few words: what's wrong, if anything, then when the list was last fetched. The time is the
    /// copy in use, from its last successful refresh: a failed one keeps the old copy, and a later success replaces it
    /// and clears the error. Refresh All skips switched-off subscriptions, so theirs stays when they were last updated.
    /// One view a line, for `StatusPlacement` to line up at the card's end or under the counts.
    @ViewBuilder private func status(copy: Subscription?, ink: FocusInk) -> some View {
        let date = copy?.importedAt
        let (color, text, issue) = SubscriptionStatus.of(entry, copy: copy, failing: sites.filter(store.isFailing).count, store: store)
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).foregroundStyle(ink.secondary)
        }
        .font(LibraryFont.caption).lineLimit(1).fixedSize()
        // Under a problem, the time on a line of its own.
        if issue, let date {
            Text(L10n.text("Updated %@", relative(date))).foregroundStyle(ink.secondary.opacity(0.8))
                .font(LibraryFont.caption).lineLimit(1).fixedSize()
        }
    }

    private func relative(_ date: Date) -> String { SubscriptionStatus.relative(date) }
}

/// A subscription's dot and its few words, on its card and its overview row: what's wrong, if anything, else when the list
/// was last fetched.
@MainActor enum SubscriptionStatus {
    /// The colour, the words, and whether they name a problem (the time then goes on a line of its own on the card).
    static func of(_ entry: SubscriptionEntry, copy: Subscription?, failing: Int, store: Store) -> (Color, String, Bool) {
        if store.subscriptionErrors[entry.address] != nil { return (Brand.amber, L10n.text("Couldn't refresh"), true) }
        if !entry.enabled { return (.gray, L10n.text("Off"), true) }
        if failing > 0 { return (Brand.amber, L10n.text("%lld not responding", failing), true) }
        if let date = copy?.importedAt { return (.green, L10n.text("Updated %@", relative(date)), false) }
        return (.gray, L10n.text("Not loaded yet"), false)
    }

    /// "8 sec. ago": the short form, so the end of the card stays narrow.
    nonisolated static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(L10n.locale))
    }
}

/// A subscription card's text and status. The first subview is the text (name, file, counts); each one after it is a
/// line of the status. The status goes at the end of the row where it fits beside the counts whole, its lines
/// right-aligned, and else under the counts, left-aligned: what a `ViewThatFits` of both rows picked, without building
/// the card twice.
private struct StatusPlacement: SwiftUI.Layout {
    /// Between the text and a status beside it: the row's 14 pt either side of a `Spacer(minLength: 8)`.
    private static let besideGap: CGFloat = 36
    /// Kept free after text with the status under it: the spacing and the spacer's 8 pt before the row's end.
    private static let underEnd: CGFloat = 22
    /// Between the counts and a status under them, and between the status's lines.
    private static let underGap: CGFloat = 6, lineGap: CGFloat = 3

    struct Plan {
        var beside = true
        var textWidth: CGFloat = 0
        var text: CGSize = .zero
        var lines: [CGSize] = []
        var status: CGSize = .zero
    }

    private func plan(_ width: CGFloat?, _ subviews: LayoutSubviews) -> Plan {
        guard let text = subviews.first else { return Plan() }
        var plan = Plan()
        plan.lines = subviews.dropFirst().map { $0.sizeThatFits(.unspecified) }
        plan.status = CGSize(width: plan.lines.map(\.width).max() ?? 0,
                             height: plan.lines.map(\.height).reduce(0, +) + Self.lineGap * CGFloat(max(0, plan.lines.count - 1)))
        let ideal = text.sizeThatFits(.unspecified).width
        let gap = plan.lines.isEmpty ? 0 : Self.besideGap + plan.status.width
        if let width, width.isFinite {
            plan.beside = ideal + gap <= width
            plan.textWidth = max(0, plan.beside ? width - gap : width - Self.underEnd)
        } else {
            plan.textWidth = ideal
        }
        plan.text = text.sizeThatFits(ProposedViewSize(width: plan.textWidth, height: nil))
        return plan
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout Void) -> CGSize {
        let plan = plan(proposal.width, subviews)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        if plan.beside {
            let gap = plan.lines.isEmpty ? 0 : Self.besideGap + plan.status.width
            return CGSize(width: width ?? plan.textWidth + gap, height: max(plan.text.height, plan.status.height))
        }
        return CGSize(width: width ?? max(plan.text.width, plan.status.width) + Self.underEnd,
                      height: plan.text.height + (plan.lines.isEmpty ? 0 : Self.underGap + plan.status.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout Void) {
        guard let text = subviews.first else { return }
        let plan = plan(bounds.width, subviews)
        let textProposal = ProposedViewSize(width: plan.textWidth, height: nil)
        let lines = subviews.dropFirst()
        if plan.beside {
            text.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: textProposal)
            var y = bounds.midY - plan.status.height / 2
            for (line, size) in zip(lines, plan.lines) {
                line.place(at: CGPoint(x: bounds.maxX, y: y), anchor: .topTrailing, proposal: .unspecified)
                y += size.height + Self.lineGap
            }
        } else {
            text.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: textProposal)
            var y = bounds.minY + plan.text.height + Self.underGap
            for (line, size) in zip(lines, plan.lines) {
                line.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: .unspecified)
                y += size.height + Self.lineGap
            }
        }
    }
}

#if !os(tvOS)
/// A switch's size until the page has measured one.
private struct SubscriptionSwitchSizeKey: EnvironmentKey {
    static let defaultValue = CGSize(width: 63, height: 28)
}

extension EnvironmentValues {
    /// The size of the switch laid over each subscription card, which the card keeps room for.
    fileprivate var subscriptionSwitchSize: CGSize {
        get { self[SubscriptionSwitchSizeKey.self] }
        set { self[SubscriptionSwitchSizeKey.self] = newValue }
    }
}
#endif

enum SubscriptionText {
    /// "4 sources · 4 live", or why there's nothing.
    static func counts(_ copy: Subscription?) -> String {
        guard let copy else { return L10n.text("Not loaded yet") }
        var parts: [String] = []
        if !copy.sites.isEmpty { parts.append(L10n.text("%lld sources", copy.sites.count)) }
        if !copy.lives.isEmpty { parts.append(L10n.text("%lld live", copy.lives.count)) }
        return parts.isEmpty ? L10n.text("Nothing to show") : parts.joined(separator: " · ")
    }
}

/// A group the app makes itself (Pinned, Recommended, Drives & Servers, Telegram), drawn like a subscription.
private struct CollectionCard: View {
    @Environment(\.isFocused) private var isFocused
    let group: SourceGroup
    /// A group of the viewer's own counts every source filed in it, even one whose subscription is turned off
    /// and so shows nowhere yet (#8077): the card said 0 for a group the viewer had just filled.
    let count: Int
    var body: some View {
        let ink = FocusInk(focused: focused)
        VStack(alignment: .leading, spacing: LibraryMetrics.padding * 0.85) {
            HStack(alignment: .top, spacing: 12) {
                GlyphTile(symbol: style.symbol, tint: style.tint, size: LibraryMetrics.icon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text(group.title)).font(LibraryFont.headline).foregroundStyle(ink.primary).lineLimit(1)
                    Text(style.subtitle).font(LibraryFont.caption).foregroundStyle(ink.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Text(L10n.text("%lld sources", count)).font(LibraryFont.subheadline.weight(.semibold)).foregroundStyle(ink.primary)
                Spacer(minLength: 0)
                #if !os(tvOS)
                Image(systemName: "chevron.right").font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                #endif
            }
        }
        .padding(LibraryMetrics.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { LibrarySurface(tint: style.tint, focused: focused) }
        .growsIntoPage(cornerRadius: LibraryMetrics.cardRadius)
        .accessibilityElement(children: .combine)
    }
    #if os(tvOS)
    private var focused: Bool { isFocused }
    #else
    private let focused = false
    #endif
    private var style: (symbol: String, tint: Color, subtitle: String) {
        let subtitle = switch group.kind {
        case .pinned: L10n.text("Sources you pinned")
        case .telegram: L10n.text("Your Telegram channels")
        case .cloudFiles: L10n.text("Your drives and media servers")
        case .folder: L10n.text("Your own group")
        default: L10n.text("Included with Yingxia")
        }
        return (group.glyph.symbol, group.glyph.tint, subtitle)
    }
}

extension SourceGroup {
    /// The group's Kubai tile on the Sources page, also beside it in Sources to Search: a subscription's clapperboard
    /// (as its card), and each of the app's own groups its own.
    var glyph: (symbol: String, tint: Color) {
        switch kind {
        case .pinned: ("k-pin-amber", Brand.amber)
        case .telegram: ("k-send-cyan", Brand.cyan)
        case .cloudFiles: ("k-server-teal", .teal)
        case .folder: ("k-folder-blue", .blue)
        case .subscription: ("k-clapperboard-indigo", Brand.indigo)
        case .builtIn, .hidden: ("k-sparkles-indigo", Brand.indigo)
        }
    }
}

/// A small status capsule in a card's corner.
private struct StatusBadge: View {
    let text: String
    let symbol: String
    let tint: Color
    var body: some View {
        Label(text, systemImage: symbol)
            .font(LibraryFont.caption.weight(.semibold)).lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(tint.opacity(0.16), in: Capsule())
    }
}

/// A bare SF Symbol in its own colour, softened with the hierarchical style, in a square of the given size so rows
/// line up. No tile behind it.
/// A Kubai Icons line glyph (Assets.xcassets/Kubai, `l-…`): a template, tinted by the foreground style as an SF Symbol is.
struct LineIcon: View {
    let name: String
    var size: CGFloat = 16
    @AppStorage(IconStyle.key) private var style = IconStyle.kubai
    var body: some View {
        if style == .symbols, let symbol = IconStyle.symbol(for: name) {
            Image(systemName: symbol).resizable().scaledToFit()
                .fontWeight(.medium)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(name).renderingMode(.template).resizable().scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// Settings › Appearance › Icon Style (#3698): the Kubai artwork (glossy, coloured, moving while pressed) or the plain SF
/// Symbols the app drew before it. Some people found the artwork hard to get used to. One switch for every place that
/// draws Kubai art: Settings rows and tiles, the More tiles, the Sources page and its chips, the account card.
enum IconStyle: String, CaseIterable, Identifiable {
    case kubai, symbols
    static let key = "iconStyle"
    var id: String { rawValue }
    var title: String { self == .kubai ? "Kubai" : L10n.text("System Symbols") }

    /// What the app draws now, for code outside a view (views read the key with `@AppStorage`).
    static var current: IconStyle {
        UserDefaults.standard.string(forKey: key).flatMap(IconStyle.init(rawValue:)) ?? .kubai
    }

    /// The SF Symbol standing in for a Kubai artwork (`k-<icon>-<colour>`) or line glyph (`l-<icon>`); nil for a name
    /// that is neither, or an icon missing here, which keeps its artwork.
    static func symbol(for name: String) -> String? {
        guard let icon = icon(of: name) else { return nil }
        return plainSymbols[icon]
    }

    /// The artwork's own colour, for a symbol drawn where the artwork brought its colour with it (a `.primary` tint).
    static func color(of name: String) -> Color? {
        guard name.hasPrefix("k-"), let last = name.split(separator: "-").last else { return nil }
        return colors[String(last)]
    }

    /// `k-radio-tower-pink` → `radio-tower`; `l-book-open` → `book-open`.
    private static func icon(of name: String) -> String? {
        if name.hasPrefix("l-") { return String(name.dropFirst(2)) }
        guard name.hasPrefix("k-") else { return nil }
        var parts = name.dropFirst(2).split(separator: "-").map(String.init)
        if let last = parts.last, colors[last] != nil, parts.count > 1 { parts.removeLast() }
        return parts.joined(separator: "-")
    }

    private static let colors: [String: Color] = [
        "amber": Brand.amber, "blue": .blue, "brown": .brown, "coral": Color(red: 1, green: 0.45, blue: 0.38), "cyan": Brand.cyan,
        "gray": .gray, "green": .green, "indigo": Brand.indigo, "mint": .mint, "orange": .orange, "pink": .pink,
        "purple": .purple, "red": .red, "rose": Brand.rose, "slate": Color(red: 0.4, green: 0.45, blue: 0.53), "teal": .teal,
        "violet": Color(red: 0.55, green: 0.36, blue: 0.96), "yellow": .yellow,
    ]

    /// Kubai icon → SF Symbol, mostly the symbol the artwork replaced (`KubaiSymbols` the other way round).
    private static let plainSymbols: [String: String] = [
        "app-window": "macwindow", "apple": "apple.logo", "archive": "archivebox.fill", "arrow-down": "arrow.down.to.line",
        "arrow-left": "arrow.left", "arrow-right": "arrow.right.to.line", "arrow-up": "arrow.up.to.line",
        "arrow-up-down": "arrow.up.arrow.down", "audio-lines": "waveform", "badge-verified": "checkmark.seal.fill", "ban": "nosign",
        "bell": "bell.fill", "bold": "bold", "book": "text.book.closed.fill", "book-open": "book.fill", "bug": "ladybug.fill",
        "calendar": "calendar", "calendar-clock": "calendar.badge.clock", "circle": "circle.fill", "circle-check": "checkmark.circle.fill",
        "circle-minus": "minus.circle.fill", "circle-plus": "plus.circle.fill", "circle-x": "xmark.circle.fill",
        "clapperboard": "film.stack.fill", "cloud": "cloud.fill", "cloud-sun": "cloud.sun.fill", "cloud-upload": "icloud.and.arrow.up.fill",
        "compass": "safari.fill", "copy": "doc.on.doc", "copy-plus": "plus.square.on.square", "cpu": "cpu",
        "database": "cylinder.split.1x2.fill", "download": "arrow.down.circle.fill", "expand": "arrow.up.left.and.arrow.down.right",
        "eye": "eye.fill", "eye-off": "eye.slash.fill", "fast-forward": "forward.fill", "file-archive": "doc.zipper",
        "file-plus": "doc.badge.plus", "file-search": "doc.text.magnifyingglass", "file-text": "doc.text.fill", "film": "film",
        "filter": "line.3.horizontal.decrease.circle", "folder": "folder.fill", "gauge": "speedometer", "gift": "gift.fill",
        "globe": "globe", "grid": "square.grid.2x2.fill", "hand": "hand.raised.fill", "hard-drive": "externaldrive.fill",
        "hash": "number", "headphones": "headphones", "heart": "heart.fill", "history": "clock.arrow.circlepath", "home": "house.fill", "image": "photo.fill",
        "inbox": "tray.fill", "info": "info.circle.fill", "italic": "italic", "key": "key.fill", "key-round": "key.fill",
        "languages": "character.bubble", "layers": "square.3.layers.3d", "library": "books.vertical.fill", "lightbulb": "lightbulb.fill",
        "link": "link", "list": "list.bullet", "lock": "lock.fill", "lock-open": "lock.open.fill",
        "log-out": "rectangle.portrait.and.arrow.right", "mail": "envelope.fill", "maximize": "arrow.up.left.and.arrow.down.right",
        "megaphone": "megaphone.fill", "party-popper": "party.popper.fill", "merge": "arrow.triangle.merge", "message-circle": "ellipsis.bubble.fill",
        "message-square": "text.bubble.fill", "messages-square": "bubble.left.and.text.bubble.right.fill",
        "minimize": "arrow.down.right.and.arrow.up.left", "monitor": "display", "moon": "circle.lefthalf.filled",
        "move": "arrow.up.and.down", "music": "music.note", "package": "shippingbox.fill", "paintbrush": "paintbrush.fill",
        "palette": "paintpalette.fill", "panel-bottom": "dock.rectangle", "paperclip": "paperclip", "pause": "pause.fill",
        "pencil": "pencil", "picture-in-picture": "pip.fill", "pin": "pin.fill", "plane": "airplane", "play": "play.fill",
        "playlist": "music.note.list", "playlist-plus": "text.badge.plus", "plus-square": "plus.square.fill",
        "pointer": "cursorarrow", "puzzle": "puzzlepiece.extension.fill", "rabbit": "hare.fill",
        "radio-tower": "dot.radiowaves.left.and.right", "repeat": "repeat", "rotate-ccw": "arrow.counterclockwise",
        "rotate-cw": "arrow.clockwise", "rss": "list.bullet.rectangle", "scan-qr": "qrcode.viewfinder", "scan-text": "text.viewfinder",
        "scroll": "scroll.fill", "search": "magnifyingglass", "send": "paperplane.fill", "server": "server.rack",
        "settings": "gearshape.fill", "share": "square.and.arrow.up", "sidebar": "sidebar.left", "skip-forward": "forward.end.fill",
        "sliders": "slider.horizontal.3", "smartphone": "iphone", "sort": "arrow.up.arrow.down", "sparkles": "sparkles",
        "square": "square", "star": "star.fill", "subtitles": "captions.bubble.fill", "sun": "sun.max.fill", "tablet": "ipad",
        "tag": "tag.fill", "text-cursor": "character.cursor.ibeam", "timer": "timer", "toggle": "switch.2", "trash": "trash.fill",
        "triangle-alert": "exclamationmark.triangle.fill", "turtle": "tortoise.fill", "tv": "tv.fill", "type": "textformat",
        "undo": "arrow.uturn.backward", "user": "person.fill", "user-check": "person.crop.circle.badge.checkmark",
        "user-plus": "person.crop.circle.badge.plus", "user-round": "person.crop.circle.fill",
        "user-search": "person.crop.circle.badge.questionmark", "user-x": "person.crop.circle.badge.xmark", "users": "person.2.fill",
        "wand": "wand.and.stars", "wifi": "wifi", "zap": "bolt.fill",
    ]
}

struct GlyphTile: View {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.iconActive) private var active
    @AppStorage(IconStyle.key) private var style = IconStyle.kubai
    let symbol: String
    var tint: Color = .secondary
    var size: CGFloat
    /// Solid and larger, for the one symbol that leads a card; the default is the softer, smaller tile symbol.
    var bold = false
    var body: some View {
        if style == .symbols, let plain = IconStyle.symbol(for: symbol) {
            // Icon Style › System Symbols: the symbol the artwork stands for, in the row's colour, or the artwork's own
            // where the row left the colour to it (`.primary`).
            symbolImage(plain, tint: tint == .primary ? IconStyle.color(of: symbol) ?? tint : tint)
        } else if symbol.hasPrefix("k-") {
            // A Kubai Icons artwork (Assets.xcassets/Kubai, rendered from kubai-icons-static): glossy and in its own colour.
            // Its file keeps a margin for the drop shadow, so it fills the tile. A row that's off (a .secondary tint) greys it.
            KubaiGlyph(name: symbol, side: size * (bold ? 1.12 : 1), active: moving && tint != .secondary)
                .grayscale(tint == .secondary ? 1 : 0).opacity(tint == .secondary ? 0.6 : 1)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            symbolImage(symbol, tint: tint)
        }
    }
    private func symbolImage(_ name: String, tint: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: size * (bold ? 0.62 : 0.52), weight: bold ? .regular : .medium))
            .symbolRenderingMode(bold ? .monochrome : .hierarchical)
            .foregroundStyle(ink(tint))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
    private var moving: Bool {
        #if DEBUG
        // QA: every icon holds its moved pose (`-qaIconActive 1`), to check the motion frames in a screenshot.
        if UserDefaults.standard.bool(forKey: "qaIconActive") { return true }
        #endif
        return active
    }
    private func ink(_ tint: Color) -> Color {
        #if os(tvOS)
        isFocused ? .black : .white
        #else
        tint
        #endif
    }
}

/// A Kubai artwork that plays its own motion while its button is pressed (a long press holds it), under the pointer, or
/// focused on Apple TV, as the icons do on hover on icons.kubai.design. The motion is `<name>-motion` in
/// Assets.xcassets/Kubai: two rows of frames at 60 fps, captured in Chrome from the kubai-icons package (moving in
/// to the held pose, then back to rest). Only a playing icon loads its frames.
private struct KubaiGlyph: View {
    let name: String
    let side: CGFloat
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started: Date?
    @State private var holding = false
    private var playing: Bool { started != nil }
    private static let columns = 31, held = 30, last = 60

    var body: some View {
        Group {
            if let started, !reduceMotion {
                TimelineView(.animation(paused: holding)) { tick in
                    let frame = holding ? Self.held : min(Self.last, max(0, Int(tick.date.timeIntervalSince(started) * 60)))
                    Image(name + "-motion").resizable().interpolation(.high)
                        .frame(width: side * CGFloat(Self.columns), height: side * 2)
                        .offset(x: -side * CGFloat(frame % Self.columns), y: -side * CGFloat(frame / Self.columns))
                        .frame(width: side, height: side, alignment: .topLeading)
                        .clipped()
                        // A frame steps, never slides: inside a focus or press animation the strip's offset was
                        // animated too, so half of one frame and half of the next showed side by side (owner, 12-22).
                        .transaction { $0.animation = nil }
                        .onChange(of: frame) { _, index in
                            #if os(macOS)
                            if active, index >= Self.held { holding = true; return }
                            #endif
                            if index == Self.last { self.started = active ? tick.date : nil }
                        }
                }
            } else {
                Image(name).resizable().interpolation(.high).scaledToFit().frame(width: side, height: side)
            }
        }
        // The still and the strip swap in place, with no fade or slide of their own.
        .transaction(value: playing) { $0.animation = nil }
        .onChange(of: active) { _, on in
            if on { play() }
            else if holding { started = Date().addingTimeInterval(-0.5); holding = false }
        }
        .onAppear { if active { play() } }
        .onDisappear { stop() }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { stop() } else if active { play() }
        }
    }

    /// Whether this artwork has a motion strip at all: most don't (49 of the catalog's stills do), and swapping
    /// to a missing `<name>-motion` drew nothing while the row was hovered, pressed or focused (#7945). Those
    /// icons stay on their still, as they do with Reduce Motion on.
    private var hasMotion: Bool {
        #if canImport(UIKit)
        UIImage(named: name + "-motion") != nil
        #elseif canImport(AppKit)
        NSImage(named: name + "-motion") != nil
        #else
        false
        #endif
    }
    private func play() {
        guard !reduceMotion, !playing, hasMotion else { return }
        started = Date()
    }

    private func stop() {
        started = nil
        holding = false
    }
}

extension CloudProvider {
    /// The drive's Kubai artwork on its tile (Assets.xcassets/Kubai).
    var kubai: String {
        switch self {
        case .quark: "k-cloud-blue"
        case .uc: "k-hard-drive-orange"
        case .pan115: "k-archive-mint"
        case .tianyi: "k-cloud-sun-red"
        case .pan123: "k-database-green"
        case .guangya: "k-sun-yellow"
        case .yun139: "k-cloud-teal"
        case .baidu: "k-cloud-indigo"
        case .aliyun: "k-package-purple"
        case .xunlei: "k-zap-cyan"
        }
    }
    /// The drive whose files a signed-in tile opens. Every drive has one (XunleiFilesTests.everyCloudDriveCardBrowses).
    var filesDrive: CloudFilesDrive {
        switch self {
        case .quark: .quark
        case .uc: .uc
        case .pan115: .pan115
        case .tianyi: .tianyi
        case .pan123: .pan123
        case .guangya: .guangya
        case .yun139: .yun139
        case .baidu: .baidu
        case .aliyun: .aliyun
        case .xunlei: .xunlei
        }
    }
}

/// A cloud drive: its mark, its name, and whether it's connected.
private struct DriveTile: View {
    let provider: CloudProvider
    let signedIn: Bool
    var body: some View {
        ConnectTile(title: provider.name, status: L10n.text(signedIn ? "Connected" : "Sign In"), connected: signedIn, tint: provider.tint) {
            GlyphTile(symbol: provider.kubai, tint: provider.tint, size: LibraryMetrics.tileIcon)
        }
        .accessibilityValue(L10n.text(signedIn ? "Signed In" : "Not Signed In"))
    }
}

/// A platform account: Bilibili's mark, Douyin's note, or a source's monogram, and who is signed in.
private struct AccountTile: View {
    let account: LibraryAccount
    var body: some View {
        ConnectTile(title: account.title, status: account.summary, connected: account.signedIn, tint: tint) { icon }
    }
    private var tint: Color {
        switch account.kind {
        case .bilibili: BilibiliMark.pink
        case .douyin: Color(red: 0.15, green: 0.85, blue: 0.85)
        case .source: MonogramIcon.tint(for: account.title)
        }
    }
    @ViewBuilder private var icon: some View {
        switch account.kind {
        case .bilibili: GlyphTile(symbol: "k-tv-pink", tint: BilibiliMark.pink, size: LibraryMetrics.tileIcon)
        case .douyin: GlyphTile(symbol: "k-music-slate", tint: .primary, size: LibraryMetrics.tileIcon)
        case .source: GlyphTile(symbol: "k-user-round-indigo", tint: tint, size: LibraryMetrics.tileIcon)
        }
    }
}

/// A compact tile for something to connect: its icon, its name, and a status line that turns green with a check once
/// it's connected. Not connected, the icon is muted and the tile carries only a hint of its colour.
struct ConnectTile<Icon: View>: View {
    @Environment(\.isFocused) private var isFocused
    let title: String
    let status: String
    let connected: Bool
    let tint: Color
    @ViewBuilder var icon: Icon
    var body: some View {
        let ink = FocusInk(focused: focused)
        // Name and status on one line in the Mac's wide tiles; the status under the name elsewhere, where a phone's
        // two-column grid would cut both short. Every tile of a grid takes the same layout, so the grid stays even.
        Group {
        #if os(macOS)
        HStack(spacing: 10) {
            icon
            name(ink).minimumScaleFactor(0.85)
            Spacer(minLength: 6)
            statusLine(ink)
        }
        #else
        HStack(spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                name(ink).minimumScaleFactor(0.8)
                statusLine(ink)
            }
            Spacer(minLength: 0)
        }
        #endif
        }
        .padding(.horizontal, LibraryMetrics.padding * 0.8).padding(.vertical, LibraryMetrics.padding * 0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LibrarySurface(tint: tint, focused: focused, strength: connected ? 1.2 : 0.45) }
        .growsIntoPage(cornerRadius: LibraryMetrics.cardRadius)
        .accessibilityElement(children: .combine)
    }
    private func name(_ ink: FocusInk) -> some View {
        Text(title).font(LibraryFont.subheadline.weight(.semibold)).foregroundStyle(ink.primary).lineLimit(1)
    }
    private func statusLine(_ ink: FocusInk) -> some View {
        HStack(spacing: 4) {
            if connected { Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.hierarchical).foregroundStyle(focused ? Color.black.opacity(0.6) : .green) }
            if !status.isEmpty { Text(status).lineLimit(1) }
        }
        .font(LibraryFont.caption.weight(connected ? .semibold : .regular))
        .foregroundStyle(connected ? AnyShapeStyle(ink.primary) : AnyShapeStyle(ink.secondary))
    }
    #if os(tvOS)
    private var focused: Bool { isFocused }
    #else
    private let focused = false
    #endif
}

/// One row card: an icon, a title with a line under it, and a chevron or a switch.
private struct LibraryRow: View {
    @Environment(\.isFocused) private var isFocused
    let symbol: String
    let tint: Color
    let title: String
    var value: String? = nil
    var dimmed = false
    /// A switch's state, drawn in place of the chevron.
    var toggle: Bool? = nil
    /// A row that opens a menu of choices: up-and-down chevrons, as a menu picker draws, in place of the page chevron.
    var choice = false
    var body: some View {
        let ink = FocusInk(focused: focused)
        HStack(spacing: 14) {
            GlyphTile(symbol: symbol, tint: dimmed ? .secondary : tint, size: LibraryMetrics.rowIcon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(LibraryFont.subheadline.weight(.semibold)).foregroundStyle(ink.primary).lineLimit(1)
                if let value, !value.isEmpty {
                    Text(value).font(LibraryFont.caption).foregroundStyle(ink.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let toggle {
                SwitchGlyph(on: toggle)
            } else {
                #if !os(tvOS)
                Image(systemName: choice ? "chevron.up.chevron.down" : "chevron.right").font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                #endif
            }
        }
        .padding(.horizontal, LibraryMetrics.padding).padding(.vertical, LibraryMetrics.padding * 0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LibrarySurface(tint: tint, focused: focused, strength: 0.6) }
        .opacity(dimmed ? 0.7 : 1)
        .growsIntoPage(cornerRadius: LibraryMetrics.cardRadius)
        .accessibilityElement(children: .combine)
    }
    #if os(tvOS)
    private var focused: Bool { isFocused }
    #else
    private let focused = false
    #endif
}

/// A switch drawn as one, for a row that flips a setting when pressed (a real Toggle can't sit in a card button).
private struct SwitchGlyph: View {
    let on: Bool
    var body: some View {
        #if os(tvOS)
        let width: CGFloat = 76, height: CGFloat = 44
        #else
        let width: CGFloat = 46, height: CGFloat = 28
        #endif
        Capsule().fill(on ? Color.green : Color.secondary.opacity(0.35))
            .frame(width: width, height: height)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).padding(2.5).shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: on)
            .accessibilityHidden(true)
    }
}

/// An empty part of the library: what goes there and the button that adds it.
private struct LibraryEmptyCard: View {
    let symbol: String
    let title: String
    let message: String
    let action: String
    let perform: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            GlyphTile(symbol: symbol, tint: Brand.indigo, size: LibraryMetrics.icon * 1.2)
            VStack(spacing: 4) {
                Text(title).font(LibraryFont.headline)
                Text(message).font(LibraryFont.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: perform) { Label(action, systemImage: "plus") }
                .controlButton(prominent: true)
        }
        .padding(LibraryMetrics.padding * 1.6)
        .frame(maxWidth: .infinity)
        .background { LibrarySurface(tint: Brand.indigo, focused: false, strength: 0.5) }
    }
}

/// The viewer's own groups (#10954), reached from Manage's Groups row: every group, empty ones too, whether or not
/// its card shows among the subscriptions. A row opens the group's sources as its card does, and its menu is the
/// card's (`SourceFolderActions`: add sources, hide or show, rename, reorder, delete); New Group ends the list.
/// Apple TV gets no sheet and no alert on this pushed page (#272): adding sources stays off there, as on the card,
/// and naming a group is a field in the page instead of the naming alert.
private struct SourceGroupsView: View {
    @Environment(Store.self) private var store
    #if os(tvOS)
    /// The group being renamed in the page, or a new one being named; the name being typed.
    @State private var editingFolderID: String?
    @State private var creatingGroup = false
    @State private var draftName = ""
    #else
    @State private var namingFolder: SourceFolderNaming?
    @State private var addingToFolder: SourceFolder?
    #endif

    var body: some View {
        let groups = store.sourceGroups(includeHidden: false)
        ScrollView {
            VStack(alignment: .leading, spacing: LibraryMetrics.sectionSpacing) {
                LibrarySection(id: "groups", title: L10n.text("Groups"), count: store.sourceFolders.folders.count,
                               footer: store.sourceFolders.isEmpty ? L10n.text("Your own group for sources") : nil) {
                    VStack(alignment: .leading, spacing: LibraryMetrics.gridSpacing) {
                        LibraryGrid(minimum: LibraryMetrics.rowMin) {
                            ForEach(store.sourceFolders.folders) { folder in
                                // An empty group has no group of sources yet; its row still opens, as its card does.
                                let group = groups.first { $0.folderID == folder.id }
                                    ?? SourceGroup(kind: .folder(folder.id), title: folder.name, sites: [])
                                RouteLink { SitesView(only: group.id) } label: {
                                    LibraryRow(symbol: "k-folder-blue", tint: .blue, title: folder.name,
                                               value: L10n.text("%lld sources", store.sourceCount(in: group)))
                                }
                                .tileButton()
                                .contextMenu {
                                    #if os(tvOS)
                                    SourceFolderActions(folder: folder) { renameGroup($0) }
                                    #else
                                    SourceFolderActions(folder: folder, add: { addingToFolder = $0 }) { renameGroup($0) }
                                    #endif
                                }
                                .accessibilityIdentifier("sources.group." + folder.id)
                            }
                            Button { newGroup() } label: {
                                LibraryRow(symbol: "k-folder-blue", tint: .blue, title: L10n.text("New Group…"),
                                           value: L10n.text("Your own group for sources"))
                            }
                            .tileButton()
                            .accessibilityIdentifier("sources.newGroup")
                        }
                        #if os(tvOS)
                        if creatingGroup {
                            nameEditor(action: L10n.text("Create")) {
                                store.newSourceFolder(named: draftName, with: nil)
                                creatingGroup = false
                            }
                        } else if let folder = editingFolderID.flatMap(store.sourceFolders.folder(id:)) {
                            nameEditor(action: L10n.text("Rename")) {
                                store.sourceFolders.rename(folder.id, to: draftName)
                                editingFolderID = nil
                            }
                        }
                        #endif
                    }
                }
            }
            .pageContainer()
        }
        .screenBackdrop()
        // The page is titled Groups: no second heading.
        .environment(\.librarySectionOwnsPage, true)
        .screenTitle(L10n.text("Groups"))
        #if !os(tvOS)
        .sourceFolderNaming($namingFolder)
        .sheet(item: $addingToFolder) { SourceFolderPicker(folder: $0) }
        #endif
    }

    private func newGroup() {
        #if os(tvOS)
        draftName = ""
        editingFolderID = nil
        creatingGroup = true
        #else
        namingFolder = .new(nil)
        #endif
    }

    private func renameGroup(_ folder: SourceFolder) {
        #if os(tvOS)
        draftName = folder.name
        creatingGroup = false
        editingFolderID = folder.id
        #else
        namingFolder = .rename(folder)
        #endif
    }

    #if os(tvOS)
    /// Naming a group in the page, where the alert can't go (#272).
    @ViewBuilder private func nameEditor(action: String, commit: @escaping () -> Void) -> some View {
        HStack(spacing: 16) {
            TextField(L10n.text("Name"), text: $draftName)
                .accessibilityIdentifier("sources.group.nameField")
            Button(action, action: commit)
                .accessibilityIdentifier("sources.group.nameCommit")
            Button(L10n.text("Cancel")) {
                editingFolderID = nil
                creatingGroup = false
            }
            .accessibilityIdentifier("sources.group.nameCancel")
        }
    }
    #endif
}

// MARK: Add a Source

#if !os(tvOS)
/// Adding to the library: one box to paste anything into (a link, a share message, a post with several links), the
/// links it holds picked out as you paste, and one button that adds them all. Each link's kind (TVBox, M3U, Venera,
/// Legado, LX Music, AList) is worked out when it's added. A file, a media server and live plugins sit under it.
struct AddSourceSheet: View {
    /// Told the address of the one subscription a link added, before the page closes (#9483).
    var added: ((String) -> Void)? = nil
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @FocusState private var naming: Bool
    @State private var text = ""
    @State private var choosesFile = false
    @State private var server: AListServer?
    @State private var failure: String?
    /// A picked file that couldn't be added is said in an alert: the line above Add is easy to miss, and can be
    /// scrolled away from Add from File below it (#9785).
    @State private var fileFailed = false
    @State private var adding = false
    /// The page this is to `ImportConflictDialog`: a question about a picked file's name shows here only (#1682).
    @State private var conflictPresenter = UUID()
    @State private var customName = ""
    /// The viewer's own group (`SourceFolders`) every source the link brings goes into; nil leaves them in the
    /// subscription's own group.
    @State private var group: String?
    @State private var namingGroup: SourceFolderNaming?
    /// Check Before Importing (#3216): off unless the viewer turns it on.
    @AppStorage(SubscriptionImportCheck.key) private var checksBeforeImport = false
    /// This page, for the subscriptions its check holds back (#3216): only it shows their review, and closing it drops them.
    @State private var presenter = UUID()
    /// The links being added; closing the page cancels it, and with it the check (#3216).
    @State private var addRun: Task<Void, Never>?
    #if os(iOS)
    @State private var detent = PresentationDetent.medium
    #endif

    /// The links in `text`, read once per change (`readLinks`). Read while the page drew, several times each, a long paste
    /// (a whole configuration, say) held the main thread until the system stopped the app.
    @State private var links: [String] = []
    private var canAdd: Bool { !adding && !store.importing && !links.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    pasteBox
                    if links.isEmpty { hint } else { found }
                    if !links.isEmpty {
                        // Naming the subscription at add time: it would otherwise go in as its host
                        // name, renamable only afterwards one list at a time (#3809).
                        TextField(L10n.text("Name (Optional)"), text: $customName)
                            .focused($naming)
                            .textFieldStyle(.plain)
                            .font(LibraryFont.body)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .padding(14)
                            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
                    }
                    groupChoice
                    checkChoice
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle").font(LibraryFont.footnote).foregroundStyle(Brand.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    addButton
                    otherWays.padding(.top, 6)
                }
                .padding(.horizontal, sheetGutter).padding(.vertical, 20)
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
                .animation(.smooth(duration: 0.25), value: links)
                .task(id: text) { await readLinks() }
            }
            .scrollDismissesKeyboard(.interactively)
            #if os(iOS)
            // Tapping the blank page puts the keyboard down too (#10790): scrolling and Done already did,
            // but the page is short enough that there is often nothing to scroll. The fields, buttons and
            // rows keep their own taps; only a tap that lands on none of them reaches this.
            .onTapGesture { focused = false; naming = false }
            #endif
            .background { Backdrop() }
            .navigationTitle(L10n.text("Add a Source"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                #if os(iOS)
                // Return makes a new line in the box, so the keyboard needs a way out (#9786).
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L10n.text("Done")) { focused = false; naming = false }
                }
                #endif
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large], selection: $detent)
        #else
        // Tall enough for the ways-to-add card and the Encrypt a Script row below the Add button without scrolling.
        .frame(minWidth: 520, idealWidth: 560, minHeight: 440, idealHeight: 630)
        #endif
        .onAppear {
            store.importError = nil
            if !store.subscriptionAddress.isEmpty { text = store.subscriptionAddress }
            #if DEBUG
            // `-qaAddText "…"` fills the box, to see what it picks out; `-qaAddGroup <name>` chooses that group.
            if let sample = UserDefaults.standard.string(forKey: "qaAddText") { text = sample }
            if let name = UserDefaults.standard.string(forKey: "qaAddGroup") {
                group = store.sourceFolders.folders.first { $0.name == name }?.id
            }
            #endif
            var autofocus = text.isEmpty
            #if DEBUG && os(iOS)
            // `-qaAddSheetFull 1`: the sheet at full height without the keyboard, to see all of it in one screenshot.
            if UserDefaults.standard.bool(forKey: "qaAddSheetFull") { detent = .large; autofocus = false }
            #endif
            focused = autofocus
        }
        .copyingFileImporter(isPresented: $choosesFile, allowedContentTypes: SubscriptionFile.types, allowsMultipleSelection: true) { result in
            store.importConflicts.start(conflictPresenter) {
                // Cancelling the picker or the question about a clashing name keeps the sheet open as it was (#1682).
                switch await store.importSubscriptionFiles(result, group: chosenGroup, presenter: conflictPresenter) {
                case .imported: dismiss()
                case .failed:
                    failure = store.importError
                    fileFailed = failure != nil
                case .cancelled: break
                }
            }
        }
        .alert(L10n.text("Couldn't Add the File"), isPresented: $fileFailed) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: { Text(failure ?? "") }
        .sheet(item: $server) { AListServerForm(server: $0, saved: {}) }
        // The check the viewer asked for found failing sources or live playlists (#3216): they pick what to import, one
        // held subscription after another. Links that failed to load stay in the box; the sheet closes when none did.
        .heldImportReview(store, presenter: presenter)
        // Closing the page stops the links still being added and their check, and what it held is not imported
        // (#3216). The review on top of it doesn't count: if the page goes while one shows, the review drops it.
        .onDisappear {
            addRun?.cancel()
            store.reviews.dropHeldImports(for: presenter)
        }
        // A group made here is chosen at once.
        .sourceFolderNaming($namingGroup) { group = $0 }
        // A picked file named like one already added asks Replace or Keep Both (#1682).
        .importConflictDialog(presenter: conflictPresenter)
    }

    /// The chosen group, if it still exists (it may have been deleted on another device meanwhile).
    private var chosenGroup: String? { group.flatMap { store.sourceFolders.folder(id: $0)?.id } }

    /// Which of the viewer's own groups the sources go into: None, each group, or a new one named here. A group works
    /// like a tag the viewer makes once and then picks for each source they add.
    private var groupChoice: some View {
        let folders = store.sourceFolders.folders
        let chosen = chosenGroup.flatMap { id in folders.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 8) {
            AddSheetCard {
                Menu {
                    Button { group = nil } label: {
                        Label(L10n.text("None"), menuIcon: chosen == nil ? "checkmark" : "folder.badge.minus")
                    }
                    .accessibilityIdentifier("sources.add.group.none")
                    if !folders.isEmpty {
                        Divider()
                        ForEach(folders) { folder in
                            Button { group = folder.id } label: {
                                Label(folder.name, menuIcon: chosen?.id == folder.id ? "checkmark" : "folder")
                            }
                            .accessibilityIdentifier("sources.add.group." + folder.id)
                        }
                    }
                    Divider()
                    Button { namingGroup = .new(nil) } label: { Label(L10n.text("New Group…"), menuIcon: "folder.badge.plus") }
                        .accessibilityIdentifier("sources.add.group.new")
                } label: {
                    AddSheetRow(symbol: "folder", tint: .blue, title: L10n.text("Group"), opensPage: false,
                                value: chosen?.name ?? L10n.text("None"), chooses: true)
                }
                .menuStyle(.button).buttonStyle(AddSheetRowStyle()).menuIndicator(.hidden)
                .disabled(adding || store.importing)
                .accessibilityIdentifier("sources.add.group")
            }
            Text(L10n.text("Every source the link brings goes into this group. Make groups here or with New Group on the Sources page."))
                .font(LibraryFont.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
        }
    }

    /// Check Before Importing (#3216): the viewer's own choice, off by default. Only the links added here are checked.
    private var checkChoice: some View {
        VStack(alignment: .leading, spacing: 8) {
            AddSheetCard {
                Toggle(isOn: $checksBeforeImport) {
                    FormLabel(symbol: SubscriptionImportCheck.symbol, tint: .green, title: L10n.text("Check Before Importing"))
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .disabled(adding || store.importing)
                .settingsSwitch()
                .accessibilityIdentifier("sources.add.check")
            }
            Text(L10n.text("Asks each source and live playlist first; when any don't respond or can't be checked, you choose what to import. Files and links from other devices import as they are."))
                .font(LibraryFont.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
        }
    }

    #if os(macOS)
    private let sheetGutter: CGFloat = 24
    #else
    private let sheetGutter: CGFloat = 20
    #endif

    private var pasteBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L10n.text("Paste or type a link"), text: $text,
                      prompt: Text(L10n.text("Paste anything with a link in it")), axis: .vertical)
                .lineLimit(4...10)
                .textFieldStyle(.plain)
                .font(LibraryFont.body)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused($focused)
                .onSubmit(add)
                .accessibilityIdentifier("sources.add.address")
            HStack {
                Spacer(minLength: 0)
                if text.isEmpty {
                    PasteButton(payloadType: String.self) { strings in
                        if let pasted = strings.first { text = pasted }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .appControlSize(.small)
                } else {
                    Button { text = ""; failure = nil } label: { Label(L10n.text("Clear"), systemImage: "xmark.circle") }
                        .buttonStyle(.plain).font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
    }

    /// Before anything's pasted: what it takes.
    private var hint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text("Paste any of these links; Yingxia works out what it is."))
            Text(L10n.text("TVBox · M3U · Venera · Legado · LX Music · AList · AngelLive · RSS · Podcasts"))
        }
        .font(LibraryFont.footnote).foregroundStyle(.secondary)
    }

    /// A long text is read off the main thread; Add waits for it.
    private func readLinks() async {
        let typed = text
        if typed.utf8.count <= 2_000 { links = PastedLinks.find(in: typed); return }
        links = []
        let read = await Task.detached(priority: .userInitiated) { PastedLinks.find(in: typed) }.value
        if !Task.isCancelled { links = read }
    }

    /// The links found in what was pasted, each with where it's from. Lazy: a long paste can hold thousands.
    private var found: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            Text(links.count == 1 ? L10n.text("Found 1 link") : L10n.text("Found %lld links", links.count))
                .font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(links, id: \.self) { link in
                HStack(spacing: 12) {
                    Image(systemName: PastedLinks.symbol(for: link))
                        .font(LibraryFont.body).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(URL(string: link)?.host() ?? link).font(LibraryFont.subheadline.weight(.semibold)).lineLimit(1)
                        Text(link).font(LibraryFont.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var addButton: some View {
        // Busy covers a background import too (launch refresh, auto-update): it holds `store.importing`
        // and greys this button out, which read as a broken paste with nothing saying why (#5067).
        let busy = adding || store.importing
        let label: String = {
            if let progress = store.importCheckProgress, progress.total > 0 {
                return L10n.text("Checking %lld of %lld", progress.checked, progress.total)
            }
            if busy { return L10n.text("Importing…") }
            return links.count > 1 ? L10n.text("Add %lld Links", links.count) : L10n.text("Add")
        }()
        return Button(action: add) {
            HStack(spacing: 8) {
                if busy { ProgressView().appControlSize(.small) }
                Text(label).monospacedDigit()
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SheetButtonStyle(prominent: true))
        .disabled(!canAdd)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("sources.add.confirm")
    }

    /// The other ways to add, as rows of one card under the Add button (owner, 12-12: the row of small grey links read
    /// poorly and cut its titles short), then Encrypt a Script, a tool rather than a way to add, in a card of its own.
    private var otherWays: some View {
        VStack(alignment: .leading, spacing: 10) {
            AddSheetCard {
                Button { choosesFile = true } label: {
                    AddSheetRow(symbol: "doc.badge.plus", tint: .orange, title: L10n.text("Add from File…"), opensPage: false)
                }
                .disabled(adding || store.importing)
                .help(L10n.text("A TVBox JSON subscription, an M3U or TXT live playlist, Python (.py) and JavaScript (.js) spiders, or a local novel (TXT, EPUB or PDF), several at once."))
                .accessibilityIdentifier("sources.add.file")
                AddSheetDivider()
                // A phone on the same network pastes the address into a page this device serves (#3719).
                NavigationLink { LANAddView() } label: {
                    AddSheetRow(symbol: "qrcode", tint: .blue, title: L10n.text("From Another Device"), opensPage: true)
                }
                .disabled(adding || store.importing)
                .accessibilityIdentifier("sources.add.lan")
                AddSheetDivider()
                Button { server = AListServer(name: "", address: "") } label: {
                    AddSheetRow(symbol: "server.rack", tint: .blue, title: L10n.text("Media Server"), opensPage: false)
                }
                .help(L10n.text("AList, WebDAV, Emby, Plex or fnOS, shown in Cloud Files"))
                if store.extrasUnlocked {
                    AddSheetDivider()
                    NavigationLink { LivePluginsView() } label: {
                        AddSheetRow(symbol: "dot.radiowaves.left.and.right", tint: .red, title: L10n.text("Live Plugins"), opensPage: true)
                    }
                }
            }
            // A spider made into a private script to share, without the CLI (#6264).
            if store.extrasUnlocked {
                AddSheetCard {
                    NavigationLink { PrivateScriptMakerView() } label: {
                        AddSheetRow(symbol: "lock.fill", tint: .blue, title: L10n.text("Encrypt a Script"), opensPage: true)
                    }
                    .accessibilityIdentifier("sources.add.encrypt")
                }
                .padding(.top, 10)
                Text(L10n.text("Make a private script (.yxpy, .yxjs) from a Python or JavaScript spider, to share."))
                    .font(LibraryFont.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
            }
        }
        .buttonStyle(AddSheetRowStyle())
    }

    /// Adds every link found, one after another. The ones that fail stay in the box with the reason; when all go in,
    /// the sheet closes.
    private func add() {
        guard canAdd else { return }
        // Adding is done typing (#10043): the keyboard goes away with the tap, instead of staying over
        // the progress and, when a link fails, over the reason and the Add button.
        focused = false
        naming = false
        let pending = links
        adding = true; failure = nil
        // The profile open at the tap (#3216): every link of the batch is imported for it, or not at all.
        let askingPage = presenter, startedIn = store.importOrigin
        let before = Set(store.subscriptions.map(\.address))
        addRun = Task {
            var failed: [String] = []
            var reason: String?
            let name = pending.count == 1 ? customName.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let group = chosenGroup, checkFor = checksBeforeImport ? askingPage : nil
            // Review this link before fetching the next document.
            // Closing the page or opening another profile stops the batch; nothing after it is added.
            for link in pending {
                guard !Task.isCancelled, store.importOrigin == startedIn else { break }
                await store.importSubscription(address: link, name: name.isEmpty ? nil : name, group: group, checkFor: checkFor,
                                               origin: startedIn)
                if let error = store.importError { failed.append(link); reason = error }
            }
            adding = false
            guard !Task.isCancelled, store.importOrigin == startedIn else { return }
            store.subscriptionAddress = ""
            if failed.isEmpty {
                store.importError = nil
            } else {
                text = failed.joined(separator: "\n")
                failure = reason
            }
            if failed.isEmpty {
                // Several at once, or one that was already here, leave the page as it was.
                let new = store.subscriptions.filter { !before.contains($0.address) }
                if new.count == 1 { added?(new[0].address) }
                dismiss()
            }
        }
    }
}

extension View {
    func heldImportReview(_ store: Store, presenter: UUID) -> some View {
        sheet(item: Binding(get: { store.pendingImport(for: presenter) }, set: { _ in }), onDismiss: {
            store.reviews.reviewClosed(for: presenter)
        }) { pending in
            ImportReviewSheet(pending: pending)
                .interactiveDismissDisabled()
        }
    }
}

/// The result of the check the viewer asked for (#3216) when something failed or could not be checked: they import
/// only the verified items, import everything, or cancel, and exactly that is imported. Not checked items are listed
/// apart from the verified ones and the failed ones. Import Verified Only is off when nothing was verified, so it
/// can't import everything.
struct ImportReviewSheet: View {
    let pending: PendingImport
    @Environment(Store.self) private var store

    private var failingSites: [SubscriptionImportCheck.SiteResult] { pending.report.sites.filter { $0.status == .failed } }
    private var uncheckedNames: [String] {
        pending.report.uncheckedSites.map(\.name) + pending.report.uncheckedLives.map(\.name)
    }
    private var canImportVerified: Bool { SubscriptionImportCheck.canImportVerifiedOnly(pending.report) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label(pending.report.hasFailures ? L10n.text("Some items didn't respond") : L10n.text("Some items weren't checked"),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(Brand.amber)
                    Text(pending.title.isEmpty ? pending.address : pending.title).font(.callout.weight(.semibold)).lineLimit(2)
                    Text(pending.report.summary).font(.callout).foregroundStyle(.secondary)
                    Text(L10n.text("Refreshing this subscription can bring back excluded items."))
                        .font(.footnote).foregroundStyle(.secondary)
                    if !failingSites.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Sources Not Responding")).font(.subheadline.weight(.semibold))
                            ForEach(failingSites) { result in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(result.site.name).font(.callout).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(reason(result.outcome)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .padding(14)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    if !pending.report.failingLives.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Live Playlists Not Responding")).font(.subheadline.weight(.semibold))
                            ForEach(Array(pending.report.failingLives.enumerated()), id: \.offset) { row in
                                Text(row.element.name).font(.callout).lineLimit(1)
                            }
                        }
                        .padding(14)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    if !uncheckedNames.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Not Checked")).font(.subheadline.weight(.semibold))
                            ForEach(Array(uncheckedNames.enumerated()), id: \.offset) { item in
                                Text(item.element).font(.callout).lineLimit(1)
                            }
                            Text(L10n.text("Not checked items weren't asked (the device was offline or the check stopped), so they don't count as verified. Import All brings them in; Import Verified Only leaves them out."))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    VStack(spacing: 10) {
                        Button {
                            store.reviews.finishPendingImport(.verifiedOnly, id: pending.id)
                        } label: {
                            Text(L10n.text("Import Verified Only (%lld)", pending.report.verifiedCount))
                                .frame(maxWidth: .infinity)
                        }
                        .prominentButton()
                        .disabled(!canImportVerified)
                        .accessibilityIdentifier("importReview.verifiedOnly")
                        if !canImportVerified {
                            Text(L10n.text("Nothing was verified, so Import Verified Only has nothing to import."))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button {
                            store.reviews.finishPendingImport(.all, id: pending.id)
                        } label: {
                            Text(L10n.text("Import All (%lld)", pending.report.totalCount))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("importReview.all")
                        Button(role: .cancel) {
                            store.reviews.finishPendingImport(.cancel, id: pending.id)
                        } label: { Text(L10n.text("Cancel")).frame(maxWidth: .infinity) }
                        .accessibilityIdentifier("importReview.cancel")
                    }
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { Backdrop() }
            .navigationTitle(L10n.text("Import Subscription"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    private func reason(_ outcome: SourceCheck.Outcome) -> String {
        switch outcome {
        case .failed(let message): message
        case .timedOut: L10n.text("No Answer")
        case .skipped: L10n.text("Not Checked")
        case .working: L10n.text("Responding")
        }
    }
}

/// The links in a pasted text: web addresses (with or without https://) and Legado's import links, in order, once each.
/// A single word with a dot and no spaces counts as an address too, so "example.com/tv.json" works.
enum PastedLinks {
    nonisolated static func find(in text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var found: [(Int, String)] = []
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            for match in detector.matches(in: trimmed, range: range) {
                guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
                found.append((match.range.location, url.absoluteString))
            }
        }
        if let legado = try? NSRegularExpression(pattern: #"legado://[^\s"'<>]+"#) {
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            for match in legado.matches(in: trimmed, range: range) {
                if let swiftRange = Range(match.range, in: trimmed) { found.append((match.range.location, String(trimmed[swiftRange]))) }
            }
        }
        if found.isEmpty, !trimmed.contains(where: \.isWhitespace), trimmed.contains(".") { return [trimmed] }
        var seen = Set<String>()
        return found.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0).inserted }
    }

    /// A guess from the address alone, for the list; the real kind is found when it's fetched.
    static func symbol(for link: String) -> String {
        let lower = link.lowercased()
        let path = URL(string: link)?.path().lowercased() ?? lower
        if lower.hasPrefix("legado://") { return "text.book.closed" }
        if path.hasSuffix(".m3u") || path.hasSuffix(".m3u8") || path.hasSuffix(".txt") { return "tv" }
        if path.hasSuffix(".js") || path.hasSuffix(".py") { return "chevron.left.forwardslash.chevron.right" }
        if path.hasSuffix(".json") { return "list.bullet.rectangle" }
        return "link"
    }
}

/// A card of rows in Add a Source, drawn as the paste box above it is.
private struct AddSheetCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// One way to add: its icon on a small tile (as Settings rows have), its title in full, and a chevron when it opens a
/// page of its own. A choice (the group) shows what is chosen, with the up-and-down chevrons of a menu.
private struct AddSheetRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let opensPage: Bool
    var value: String? = nil
    var chooses = false
    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: symbol, tint: tint)
            Text(title).font(LibraryFont.body).foregroundStyle(.primary)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let value {
                Text(value).font(LibraryFont.body).foregroundStyle(.secondary).lineLimit(1)
            }
            if chooses {
                Image(systemName: "chevron.up.chevron.down").font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            if opensPage {
                Image(systemName: "chevron.right").font(LibraryFont.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, AddSheetRow.verticalPadding)
        .frame(maxWidth: .infinity, minHeight: AddSheetRow.minHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
    #if os(macOS)
    static let minHeight: CGFloat = 40, verticalPadding: CGFloat = 6
    #else
    static let minHeight: CGFloat = 50, verticalPadding: CGFloat = 8
    #endif
}

/// The line between two rows, starting under the titles as in a grouped list.
private struct AddSheetDivider: View {
    var body: some View { Divider().padding(.leading, 14 + AddSheetDivider.icon + 12) }
    #if os(macOS)
    static let icon: CGFloat = 22
    #else
    static let icon: CGFloat = 30
    #endif
}

/// A row lights up while pressed, as a list row does; a disabled row fades.
private struct AddSheetRowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.08 : 0))
            .opacity(enabled ? 1 : 0.45)
    }
}

private struct SheetButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(LibraryFont.body.weight(.semibold)).lineLimit(1)
            .foregroundStyle(.primary)
            .padding(.horizontal, 18).padding(.vertical, 13)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.primary.opacity(prominent ? 0.1 : 0.06))
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.9), value: configuration.isPressed)
    }
}

/// Lays its children out in rows, wrapping to the next when one runs out of width.
struct FlowLayout: SwiftUI.Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }
    private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }
    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                let next = row.y + row.height + spacing
                rows.append(row)
                row = Row(y: next)
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
#endif

#if os(tvOS)
/// Adding on Apple TV: the address typed with the remote (or from the phone's keyboard), then Add. Cloud drives sign
/// in from their tiles on the library itself.
struct TVAddSourcePage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The viewer's own group the sources go into. Chosen by pressing the row, which steps through None and each group:
    /// a pushed Apple TV page can't show a menu sheet or an alert (#272), so a new group is made on the Sources page.
    @State private var group: String?
    var body: some View {
        @Bindable var store = store
        let empty = store.subscriptionAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        TVSettingsSubpage(symbol: "plus.square.on.square", title: L10n.text("Add a Source"),
                          subtitle: L10n.text("TVBox JSON, M3U or TXT playlists, AList, Venera comics, Legado books, LX Music, AngelLive plugins, RSS and podcasts.")) {
            // Paste the address on a phone instead of typing it with the remote (#3719).
            TVSettingsSection(footer: L10n.text("Scan the code with your phone's camera, or open the address in a browser on a device on the same network.")) {
                TVSettingsLink(title: L10n.text("Add from Another Device")) { LANAddView() }
            }
            // A new Apple TV takes the whole setup from Yingxia on an iPhone or iPad instead.
            TVSettingsSection(footer: L10n.text("Scan a code with an iPhone or iPad that has Yingxia to copy its setup here.")) {
                TVSettingsLink(title: L10n.text("Copy from iPhone or iPad")) { BackupReceiveView() }
            }
            TVSettingsSection(title: L10n.text("Address"), footer: store.importError ?? L10n.text("Type with the remote, or with your iPhone's keyboard when it offers to help.")) {
                TVSettingsField(title: L10n.text("Subscription URL (TVBox JSON, M3U or TXT)"), text: $store.subscriptionAddress)
                TVSettingsField(title: L10n.text("Name (optional)"), text: $store.subscriptionName)
                TVSettingsAction(title: store.importing ? L10n.text("Importing…") : L10n.text("Add Subscription"), busy: store.importing) {
                    Task {
                        let before = store.subscriptions.count + SubscriptionExtra.all(store).count
                        await store.importSubscription(group: chosen?.id)
                        if store.importError == nil, store.subscriptions.count + SubscriptionExtra.all(store).count > before { dismiss() }
                    }
                }
                .disabled(store.importing || empty)
            }
            if !store.sourceFolders.isEmpty {
                TVSettingsSection(footer: L10n.text("Every source the link brings goes into this group. Make groups with New Group on the Sources page.")) {
                    TVSettingsAction(title: L10n.text("Group"), value: chosen?.name ?? L10n.text("None")) { nextGroup() }
                        .disabled(store.importing)
                        .accessibilityIdentifier("sources.add.group")
                }
            }
        }
    }

    private var chosen: SourceFolder? { group.flatMap { store.sourceFolders.folder(id: $0) } }

    /// None, then each group in turn, then None again.
    private func nextGroup() {
        let ids = [nil] + store.sourceFolders.folders.map { Optional($0.id) }
        let index = ids.firstIndex(of: chosen?.id) ?? 0
        group = ids[(index + 1) % ids.count]
    }
}
#endif

extension SubscriptionExtra {
    /// The row's Kubai artwork on the Sources page (Assets.xcassets/Kubai).
    var libraryIcon: String {
        switch self {
        case .manga: "k-book-open-orange"
        case .novel: "k-book-green"
        case .lxSource: "k-music-pink"
        case .livePlugin: "k-puzzle-purple"
        }
    }
}

/// Keeps a scroll view where it was scrolled to while its content reloads (#3638). `ScrollPosition` is iOS 18, tvOS 18
/// and macOS 15; on iOS and tvOS 17 the page rebuilds at the top, as before.
#if os(iOS)
private extension View {
    func tabBarClearance() -> some View { modifier(TabBarClearance()) }
}

/// Room below a page's scrolled content for the part of the tab bar its scroll view leaves the content under (#4410). On
/// an iPhone on iOS 18 the last tile of Sources, pushed in More, stayed about 48 points under the classic tab bar however
/// far it was scrolled: the scroll view's bottom inset held the home indicator but not the bar. Measured, not a fixed
/// height, so where the scroll view already clears the bar (every case seen on the simulators) nothing changes. iOS 26's
/// floating bar is left to the system: it shrinks while scrolling, and its pages are inset for it.
private struct TabBarClearance: ViewModifier {
    @State private var missing: CGFloat = 0
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
        } else {
            content.background { TabBarOverlap(missing: $missing) }.padding(.bottom, missing)
        }
    }
}

/// Measures, from inside a scroll view's content, how far the end of the content would still sit under a shown tab bar
/// once scrolled all the way: the scroll view's own bottom inset (safe area, keyboard), not counting margins it was
/// given, against the bar's top edge.
private struct TabBarOverlap: UIViewRepresentable {
    @Binding var missing: CGFloat

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ probe: Probe, context: Context) {
        probe.report = { value in if abs(value - missing) > 0.5 { missing = value } }
        probe.setNeedsLayout()
    }

    final class Probe: UIView {
        var report: (CGFloat) -> Void = { _ in }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() { super.layoutSubviews(); measure() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); measure() }
        override func didMoveToWindow() { super.didMoveToWindow(); measure() }

        private func measure() {
            guard let window else { return }
            let value = Self.overlap(of: self, in: window)
            // Not while SwiftUI is updating the view this reports to.
            DispatchQueue.main.async { [weak self] in self?.report(value) }
        }

        private static func overlap(of probe: UIView, in window: UIWindow) -> CGFloat {
            guard let scroll = sequence(first: probe, next: \.superview).dropFirst().first(where: { $0 is UIScrollView }) as? UIScrollView,
                  let bar = sequence(first: probe as UIResponder, next: \.next).lazy.compactMap({ $0 as? UIViewController }).first?.tabBarController?.tabBar,
                  !bar.isHidden, bar.alpha > 0.01, bar.window === window else { return 0 }
            let barTop = bar.convert(bar.bounds, to: window).minY
            let shownBottom = scroll.convert(scroll.bounds, to: window).maxY - (scroll.adjustedContentInset.bottom - scroll.contentInset.bottom)
            return max(0, (shownBottom - barTop).rounded())
        }
    }
}
#endif

/// Keeps a long page where it was scrolled to when it is rebuilt, as returning from a page or a sheet does. The
/// library uses it, and so does the sources page (#3638, #5440).
struct KeepsScrollPosition: ViewModifier {
    /// What sits above the list and can change height while the list is scrolled past it, or under another page: the
    /// sources page's health summary, which gains its bar and counts when the first source of a group answers. The
    /// scroll view keeps its offset, so everything below moved by the difference: opening a source and coming back
    /// showed the list a few rows from where it was left (#5440). The offset moves with it instead.
    var lead: Lead?

    /// The identity of the content the offset belongs to. This modifier remembers a raw offset, so when the content
    /// is rebuilt into a different, shorter shape that offset no longer refers to the same place: opening the Sources
    /// page on its Music section shrinks a long list to one section, and the remembered offset scrolled everything out
    /// of view and left a blank page even after #6622 stopped the id-based scroll (#6601). When this key changes the
    /// offset is meaningless, so the page returns to the top instead of reusing it. Returning without a change keeps
    /// the position (#3638, #5440). Pages whose content never reshapes can leave this nil.
    var resetKey: String?

    struct Lead: Equatable {
        /// What the height belongs to (the group shown): another one's is not a change to make up for.
        var id: String
        var height: CGFloat
    }

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, tvOS 18, *) { content.modifier(Kept(lead: lead, resetKey: resetKey)) } else { content }
    }

    @available(iOS 18, macOS 15, tvOS 18, *)
    private struct Kept: ViewModifier {
        let lead: Lead?
        let resetKey: String?
        @State private var position = ScrollPosition()
        /// Where the page is scrolled to, kept out of the view's state: it changes on every frame of a scroll.
        @State private var scrolled = Scrolled()

        final class Scrolled {
            var offset: CGFloat = 0
            var inset: CGFloat = 0
        }

        func body(content: Content) -> some View {
            content.scrollPosition($position)
                .onScrollGeometryChange(for: CGPoint.self) { CGPoint(x: $0.contentInsets.top, y: $0.contentOffset.y) } action: { _, new in
                    scrolled.inset = new.x
                    scrolled.offset = new.y
                }
                .onChange(of: resetKey) { old, new in
                    // The list was rebuilt into different content: the remembered offset pointed into the old shape.
                    // Top is always valid, so land there rather than scroll the new, shorter content off screen.
                    guard let old, let new, old != new else { return }
                    scrolled.offset = 0
                    // Assigning a fresh value only replaces the binding's model. A freshly pushed page can still
                    // keep its invalid offset while SwiftUI lays out the shorter filtered content (#7194, #7379).
                    // Ask the scroll position explicitly for the top so Music Sources cannot reopen on a blank page.
                    position.scrollTo(edge: .top)
                }
                .onChange(of: lead) { old, new in
                    // Only once the summary is out of sight: at the top of the page it grows in view, as it should.
                    guard let old, let new, old.id == new.id, old.height > 0, new.height > 0, new.height != old.height,
                          scrolled.offset + scrolled.inset >= old.height else { return }
                    // `scrollTo(y:)` counts from the top of the content at rest, under the bars: the offset plus the inset.
                    position.scrollTo(y: scrolled.offset + scrolled.inset + new.height - old.height)
                }
        }
    }
}

#if os(iOS) || os(macOS)
/// A subscription link copied in another app is added when the Sources page shows it (#6070): as the page
/// appears, or as the app comes back while the page is on screen, never on other screens. Only a link that
/// loads as something Add a Source accepts is added; one already added, or tried before, is left alone, and
/// one copied item is looked at once. Asking whether the clipboard holds a link shows no paste prompt; the
/// link is read only when there is one.
private struct ClipboardSubscriptions: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    /// The page is on screen, not under a pushed page or in another tab.
    @State private var showing = false

    /// The clipboard's change count last looked at.
    @MainActor private static var seenChange: Int?
    /// Links already tried, kept across launches so the same copied link is never added twice.
    private static let triedKey = "sources.clipboardLinksTried"

    func body(content: Content) -> some View {
        content
            .onAppear { showing = true; Task { await check() } }
            .onDisappear { showing = false }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, showing { Task { await check() } }
            }
    }

    private func check() async {
        guard !store.importing, let link = await Self.copiedLink(), let url = URL(string: link),
              // A copied Telegram link is a chat being shared; a channel is added on purpose, in Add a Source (#6652).
              !TelegramSource.isTelegramAddress(url),
              // Connect Agents' own address, in the prompt just copied for an agent (fd35ffdc7592).
              !AgentServerAddresses.isAgentAddress(url),
              // A Watch Together invitation, or a page shared from Yingxia (82133bd4d0ce).
              !AppLink.isOwnPage(url) else { return }
        let tried = UserDefaults.standard.stringArray(forKey: Self.triedKey) ?? []
        guard !tried.contains(link),
              !store.subscriptions.contains(where: { $0.address == link }),
              !MangaStore.shared.repositories.contains(url),
              !NovelStore.shared.lists.contains(where: { $0.address == url }) else { return }
        UserDefaults.standard.set(Array((tried + [link]).suffix(50)), forKey: Self.triedKey)
        await store.importSubscription(address: link, name: nil)
        // A link that loads as nothing Add a Source accepts (a web page, say) is passed over without a word.
        store.importError = nil
    }

    /// The http(s) link the clipboard holds, once per copied item; nil when it holds none.
    @MainActor private static func copiedLink() async -> String? {
        #if DEBUG
        // QA: `-qaClipboardLink <text>` stands in for the clipboard once per launch, since a simulator's clipboard
        // follows the Mac's.
        if let text = UserDefaults.standard.string(forKey: "qaClipboardLink") {
            guard seenChange == nil else { return nil }
            seenChange = 0
            return firstLink(text)
        }
        #endif
        #if os(iOS)
        // Read away from the main thread: reading the clipboard waits on the system, and on the viewer's answer to the
        // paste prompt, which MetricKit reported as main-thread hangs here (b2865baab665).
        let seen = seenChange
        guard let board = await Task.detached(priority: .userInitiated, operation: { readBoard(after: seen) }).value,
              board.change != seenChange else { return nil }
        seenChange = board.change
        if board.hasURLs { return board.url.flatMap(firstLink) }
        guard board.hasStrings, await hasWebLink() else { return nil }
        return await Task.detached(priority: .userInitiated, operation: { UIPasteboard.general.string }).value.flatMap(firstLink)
        #else
        let board = NSPasteboard.general
        guard board.changeCount != seenChange else { return nil }
        seenChange = board.changeCount
        guard await hasWebLink() else { return nil }
        return (board.string(forType: .URL) ?? board.string(forType: .string)).flatMap(firstLink)
        #endif
    }

    #if os(iOS)
    /// The clipboard's change count and, when it holds a link, that link (read, so the paste prompt may show); nil when it
    /// hasn't changed since `seen`.
    nonisolated private static func readBoard(after seen: Int?) -> (change: Int, hasURLs: Bool, url: String?, hasStrings: Bool)? {
        let board = UIPasteboard.general
        let change = board.changeCount
        guard change != seen else { return nil }
        if board.hasURLs { return (change, true, board.url?.absoluteString, false) }
        return (change, false, nil, board.hasStrings)
    }
    #endif

    /// Whether the clipboard's text looks like a web link, asked without reading it (so without a prompt).
    nonisolated private static func hasWebLink() async -> Bool {
        #if os(iOS)
        await withCheckedContinuation { continuation in
            UIPasteboard.general.detectPatterns(for: [\UIPasteboard.DetectedValues.probableWebURL]) { @Sendable result in
                let found = (try? result.get())?.contains(\UIPasteboard.DetectedValues.probableWebURL) ?? false
                continuation.resume(returning: found)
            }
        }
        #else
        // Macs before 15.4 never prompt, and can't ask.
        guard #available(macOS 15.4, *) else { return true }
        let link = \NSPasteboard.DetectedValues.probableWebURL
        return (try? await NSPasteboard.general.detectedPatterns(for: [link]))?.contains(link) ?? false
        #endif
    }

    nonisolated private static func firstLink(_ text: String) -> String? {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
            .first { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
    }
}
#endif
