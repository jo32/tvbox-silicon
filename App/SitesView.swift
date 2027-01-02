import CoreImage
import SwiftUI
import TVCore

struct SitesView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Choosing a source for something else (Watch Now's recommendations): only `pickable` sources are listed, the
    /// `picked` one is checked, and Select hands the source back and returns instead of opening it.
    var pick: ((Site) -> Void)? = nil
    var pickable: [Site] = []
    var picked: String? = nil
    /// What the picking page is called; Recommendation Source by default.
    var pickTitle: String? = nil
    /// One group's sources alone (a subscription opened from the library), by its id; nil for every group.
    var only: String? = nil
    @FocusState private var focusedSite: String?
    #if os(tvOS)
    @FocusState private var firstActionFocused: Bool
    #endif
    @State private var query = ""
    /// Groups the viewer folded. Every group starts open, subscriptions and hidden sources included,
    /// so nothing on the page needs finding, and stays as the viewer left it: a fold is saved and comes
    /// back on the next visit and launch (#517). Picking a source always starts open, so the current
    /// choice can be shown. `prepared` keeps the reload to once per visit, not per pushed source.
    @State private var collapsed: Set<String>
    @State private var prepared = false
    /// Groups folded during the current search. A search opens every group; clearing it shows the page's own fold
    /// again in the same update. Swapping `collapsed` in `onChange` drew one pass with every group open, hidden
    /// sources included, before the fold came back: the page flickered or folded with cards ghosting over it (#935).
    @State private var searchFold: Set<String> = []
    #if os(tvOS)
    private var folded: Set<String> { query.isEmpty ? collapsed : searchFold }
    #else
    /// iPhone, iPad and Mac show one group at a time, switched from a row of chips, rather than folding them (#994, #975,
    /// #1006): with a dozen subscriptions, the folds were a long page to scroll and fold one by one.
    private var folded: Set<String> { [] }
    /// The group chosen from the chips; saved, so the page opens on it again. Nil until one is chosen.
    @State private var group: String?
    private static let groupKey = "sources.group"
    private static let pageTop = "sources.top"
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// One column of cards on a phone reads better as one grouped list.
    private var listed: Bool { sizeClass == .compact }
    /// Counts groups changed by a sideways swipe, for the haptic tick (#1052).
    @State private var swipes = 0
    /// A phone's sources two across rather than one list (#5792): a subscription of a hundred sources is a long
    /// scroll in one column, and the cards read well at half a width. Kept, like the fold.
    /// `@StoredSetting`: a dotted `@AppStorage` key doesn't redraw on iOS 17.
    @StoredSetting("sources.twoAcross") private var twoAcross = false
    #endif
    #if !os(tvOS)
    /// A recommendation picker can narrow its existing source groups by kind. Never persisted or used in the Sources library.
    @State private var kindFilter: RecommendationSourceKind?
    /// The health the list or grid is narrowed to, from a count in the summary above it (#3892); nil shows every source.
    @State private var healthFilter: SourceHealth.Status?
    /// Hides sources that have not been checked yet (`.unknown`) unless explicitly filtered to them (#4016).
    @StoredSetting("sources.hideUnchecked") private var hideUnchecked = false
    /// Hides sources already filed into the viewer's groups from their original groups, so organizing
    /// All Sources leaves only the ungrouped ones there (#11564). Off unless turned on, as in the
    /// group picker: a grouped source otherwise stays in its subscription too.
    @StoredSetting("sources.hideGroupedSources") private var hideGroupedSources = false
    /// The sources chosen while the page is selecting, by key, to search or hide together (#6827); nil when it isn't.
    @State private var chosenSources: Set<String>?
    /// Choosing a group for the batch-selected sources (#9248).
    @State private var choosingGroupForSelected = false
    @State private var pendingGroupSites: [Site] = []
    /// The source whose name and note are being edited (#7202).
    @State private var naming: Site?
    /// How tall the health summary above the list is, and for which group (`KeepsScrollPosition`, #5440).
    @State private var summary: KeepsScrollPosition.Lead?
    #endif
    @State private var arranging = false
    /// Whether `only` named a subscription when this page opened: a subscription's group id is its
    /// address, while the pinned, built-in, Telegram and hidden groups share the page but have no
    /// subscription entry, so only a subscription page may leave when its entry goes away (#4036).
    @State private var onlyWasSubscription = false
    /// The page is already on its way out (its group was deleted, or its subscription has nothing left to show).
    @State private var leavingEmptyPage = false
    /// A page is pushed over this one (the subscription's own settings, a source). `dismiss()` called from under it went
    /// through on the next Back as well, which then left two pages at once: past the Sources library to More or Settings
    /// (#4631, #4632, #4405). Covered, the page leaves when it shows again instead.
    @State private var covered = false
    @State private var choosingHidden = false
    /// The subscription whose last shown source was just hidden here, offered for removal (#5616).
    @State private var offeredRemoval: SubscriptionEntry?
    /// Picking: the sources hidden when the page opened. One shown again from the card at the end of the list (#704)
    /// is offered at once, not only after the page is opened again (#3051): `pickable` is the list from before.
    @State private var hiddenWhenOpened: Set<String>?
    /// The current choice has been on screen, so opening on it can stop asking (#9625, #5051).
    @State private var pickedShown = false
    /// `SearchSourcesEditor`, beside the hidden sources (#1552).
    @State private var choosingSearched = false
    @State private var addingSubscription = false
    /// A group of the viewer's own being named (#3670).
    @State private var namingFolder: SourceFolderNaming?
    @State private var addingToFolder: SourceFolder?
    @Environment(\.openRoute) private var openRoute
    /// A subscription's page opened from a source's menu, outside a stack that takes `openRoute`.
    @State private var openedSubscription: Route?
    init(pick: ((Site) -> Void)? = nil, pickable: [Site] = [], picked: String? = nil, pickTitle: String? = nil, only: String? = nil) {
        self.pick = pick
        self.pickTitle = pickTitle
        self.pickable = pickable
        self.picked = picked
        self.only = only
        _collapsed = State(initialValue: pick == nil && only == nil ? Self.savedFold : [])
        #if !os(tvOS)
        _group = State(initialValue: pick == nil && only == nil ? UserDefaults.standard.string(forKey: Self.groupKey) : only)
        #endif
    }
    private static let foldKey = "sources.foldedGroups"
    private static var savedFold: Set<String> { Set(UserDefaults.standard.stringArray(forKey: foldKey) ?? []) }
    /// The sources two subscriptions carry under the same api, the later copies to hide (#4026): the first
    /// keeps its page, pins and order, so nothing the viewer relies on disappears.
    ///
    /// A plugin that serves several places is not one source: four Emby servers share `builtin.emby`'s api and its
    /// plugin, and only the address in `ext` tells them apart, so hiding repeats kept one of the four (#5992).
    private var duplicateSources: [Site] {
        guard let config = store.subscription else { return [] }
        var seen = Set<String>()
        var listed = Set<Site.ID>()
        var later: [Site] = []
        for group in store.sourceGroups(includeHidden: false) {
            // A source in one of the viewer's groups is listed there and in its subscription: the same source, not a copy.
            for site in group.sites where listed.insert(site.id).inserted {
                guard let key = site.duplicateKey(origin: site.origin(or: config.origin)) else { continue }
                if seen.contains(key) { later.append(site) } else { seen.insert(key) }
            }
        }
        return later
    }

    private func hideDuplicates() {
        guard let config = store.subscription else { return }
        store.hiddenSources.setHidden(duplicateSources, origin: config.origin, hidden: true)
    }

    private func noteSectionChange(_ section: AppSection) {
        if section != .sites { prepared = false }
    }

    /// The subscription behind this page was switched off or removed (#4036): its group is gone, so the page would come
    /// back blank. Guarded on the entry, not on the group: an enabled subscription that has not loaded yet has no group
    /// either, and must stay.
    private func noteSubscriptionChange() {
        if !covered, leavesForSubscription { dismiss() }
        else { updatePageAvailability() }
    }

    var body: some View {
        Group {
            if let config = store.subscription {
                let all = store.listedSourceGroups()
                let hiddenGroup = all.first { $0.kind == .hidden }
                let hiddenCount = hiddenGroup?.sites.count ?? 0
                let limit: Set<String>? = pick == nil ? nil : Set(pickable.map(\.key)).union(hiddenWhenOpened ?? [])
                let eligible = all.limited(to: limit)
                    // Sources still hidden stay out of a picker, as before.
                    .filter { pick == nil || $0.kind != .hidden }
                    .filter { only == nil || $0.id == only }
                let found = eligible.filtered(by: query, groupText: store.subscriptionNotes)
                #if !os(tvOS)
                // The available kinds come from every eligible source, not the current group or search.
                // A search without matches must not hide the filter that the viewer can clear.
                let kindOf = { store.sourceKindOverrides.kind(of: $0, origin: config.origin) }
                let kinds = pick == nil ? [] : RecommendationSourceKind.available(in: eligible, kindOf: kindOf)
                let activeKind = kindFilter.flatMap { kinds.contains($0) ? $0 : nil }
                let groups = hidingGrouped(RecommendationSourceKind.filter(found, by: activeKind, kindOf: kindOf))
                #else
                let groups = found
                #endif
                let sites = store.orderedSites(config)
                let visibleGroups = shown(groups)
                let pickerTarget = pick == nil || !query.isEmpty ? nil
                    : SourcePickerScroll.target(picked: picked, visibleKeys: visibleGroups.flatMap(\.sites).map(\.key))
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Layout.cardSpacing) {
                        #if os(tvOS)
                        if let only, pick == nil, query.isEmpty, let entry = store.subscriptions.first(where: { $0.address == only }) {
                            Button { openSubscription(entry) } label: { TVSettingsRowLabel(title: L10n.text("Subscription Settings"), chevron: true) }
                                .glassRow()
                                .tvFocusSection()
                                .focused($firstActionFocused)
                                .accessibilityIdentifier("sources.subscription.settings")
                        }
                        // In the page, not an alert: over a pushed page an alert never settles on Apple TV (#272).
                        if let entry = offeredRemoval, hidesEverySource(of: entry) {
                            VStack(alignment: .leading, spacing: Layout.cardSpacing) {
                                Text(removalMessage(entry)).foregroundStyle(.secondary)
                                Button { store.removeSubscription(entry) } label: { TVSettingsRowLabel(title: L10n.text("Remove “%@”", entry.title)) }
                                    .glassRow()
                                    .accessibilityIdentifier("sources.subscription.allHidden.remove")
                                Button { offeredRemoval = nil } label: { TVSettingsRowLabel(title: L10n.text("Not Now")) }
                                    .glassRow()
                            }.tvFocusSection()
                        }
                        if only == nil, pick == nil, query.isEmpty && sites.count > 1 {
                            VStack(alignment: .leading, spacing: Layout.cardSpacing) {
                                SourceOrderCard(sites: sites) { arranging = true }
                                    .focused($firstActionFocused)
                                HideSourcesCard(hidden: hiddenCount) { choosingHidden = true }
                                Button { choosingSearched = true } label: {
                                    TVSettingsRowLabel(title: L10n.text("Sources to Search"), value: store.searchSources.isLimited ? L10n.text("Limited") : nil, chevron: true)
                                }
                                .glassRow()
                                .accessibilityIdentifier("sources.searched.open")
                                // Adding a subscription lived only in Settings; offer it here too (#2694).
                                Button { openAddSubscription() } label: { TVSettingsRowLabel(title: L10n.text("Add Subscription"), chevron: true) }
                                    .glassRow()
                                    .accessibilityIdentifier("sources.add.open")
                            }.tvFocusSection()
                        }
                        #else
                        // The search order and hiding sources are under Edit (#973, #994). The subscription
                        // chips live in the pinned top bar (#2364), not here: inside this stack they scrolled
                        // away with the site list, so a long group left no way back to the other subscriptions.
                        // A search finds sources by name; the first row looks for the videos instead (#974).
                        if pick == nil, !query.isEmpty {
                            // On one subscription's page, its own sources first (#10843).
                            if let only, let scope = store.searchScope(ofGroup: only) { SearchVideosRow(query: query, scope: scope) }
                            SearchVideosRow(query: query)
                        }
                        #endif
                        // A group of the viewer's own with nothing in it yet: it stays until deleted, so say how to fill it.
                        if pick == nil, query.isEmpty, let folder = openFolder, visibleGroups.isEmpty {
                            emptyFolder(folder)
                        }
                        #if !os(tvOS)
                        if pick == nil, query.isEmpty, visibleGroups.isEmpty, let entry = onlySubscription { emptySubscription(entry) }
                        #endif
                        #if !os(tvOS)
                        if pick != nil, visibleGroups.isEmpty {
                            EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Results"),
                                         message: query.isEmpty ? nil : L10n.text("Try another keyword."))
                        }
                        #endif
                        // Counted once for every group: asking per card scanned every source for every card (#11515).
                        let all = AllSites(sites)
                        ForEach(visibleGroups) { group in
                            groupHeader(group)
                            if !folded.contains(group.id) {
                                groupSites(group, config: config, all: all, groups: groups)
                                    // Unfolds from under its header; folding only fades, as the groups below slide up.
                                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -16)), removal: .opacity))
                            }
                        }
                        // Picking leaves hidden sources out; the way to show them again is at the end, where the
                        // list runs out (#704). Not on Apple TV, where a sheet over a pushed page never settles (#272).
                        #if !os(tvOS)
                        if pick != nil, query.isEmpty, hiddenCount > 0 {
                            HideSourcesCard(hidden: hiddenCount, slim: true) { choosingHidden = true }
                        }
                        #endif
                    }.pageContainer()
                    #if !os(tvOS)
                    // The page's top, for a change of group to go back to.
                    .background(alignment: .top) { Color.clear.frame(height: 1).id(Self.pageTop) }
                    #endif
                    // Starting or clearing a search swaps the whole page at once: never as a fade.
                    .transaction(value: query) { $0.animation = nil }
                }
                #if !os(tvOS)
                // Where the page was scrolled to stays put when the health summary above the list changes height:
                // opening the first source of a group that answers gave the summary its bar and counts while the page
                // was away, and the list came back that much lower than it was left (#5440). The group change below
                // still takes a new group to its top.
                .modifier(KeepsScrollPosition(lead: summary))
                // Scrolled by hand before the current source was found: the list is the viewer's from then on (#11847).
                .onScrollByHand { if pick != nil { pickedShown = true } }
                // Another group starts at its top (#2920). Kept where the last one was scrolled to, a short group
                // drew nothing: the lazy stack stayed pages tall and the scroll view still far down it, below its
                // few sources. Removing the subscription being shown did the same, falling back to the first group.
                .onChange(of: current(groups)) { proxy.scrollTo(Self.pageTop, anchor: .top) }
                #if os(macOS)
                .macCrossfade(pick == nil ? current(groups) : "")
                #endif
                .onChange(of: activeKind) { proxy.scrollTo(Self.pageTop, anchor: .top) }
                .onChange(of: kinds) { _, new in
                    // A removed or disabled source can take the last member of a kind away.
                    if let kindFilter, !new.contains(kindFilter) { self.kindFilter = nil }
                }
                // The subscription chips stay pinned above the list while it scrolls (#2364): they are the
                // only way between groups on iPhone, iPad and Mac, and the list below them is long. tvOS
                // keeps its folds, so it has no chips to pin. Hidden while searching, as they were in the stack.
                .topBar {
                    if query.isEmpty, groups.count > 1 {
                        groupChips(groups)
                            .padding(.horizontal, Layout.gutter).padding(.vertical, 8)
                            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
                    }
                }
                // One slim row stays pinned; the kind of source, chosen far less often, is a menu in the toolbar. Two
                // stacks of chips made a bar taller than the system draws: it cut off their last row and blurred the
                // first sources under it (#9096).
                .toolbar {
                    if pick != nil, kinds.count > 1 {
                        ToolbarItem(placement: .primaryAction) { sourceKindMenu(kinds, selection: activeKind) }
                    }
                }
                #endif
                // Picking opens on the current choice rather than the top of a long page.
                .defaultFocus($focusedSite, picked)
                .onAppear {
                    if pick != nil, hiddenWhenOpened == nil { hiddenWhenOpened = Set(hiddenGroup?.sites.map(\.key) ?? []) }
                }
                // Opening on the current choice (#9625, #5051): one `scrollTo` from `onAppear` came before the
                // lazy list was laid out and was dropped, leaving the picker at the first source — the same
                // failure the episode sheet (#1173) and the chapter list (#3997) already work around. Ask
                // again, a tenth of a second apart, until the choice has been on screen (about a second at most).
                .task(id: pickerTarget) {
                    // Once shown, clearing a search or changing group leaves the list where it is (#2920).
                    guard let pickerTarget, !pickedShown else { return }
                    for _ in 0..<12 {
                        await Task.yield()
                        proxy.scrollTo(pickerTarget, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(100))
                        if pickedShown || Task.isCancelled { return }
                    }
                }
                #if os(iOS)
                .sensoryFeedback(.selection, trigger: swipes)
                #endif
                }
                .sheet(isPresented: $arranging) { SourceOrderEditor(sites: sites, automatic: store.automaticSites(config)) }
                .navigationDestination(item: $openedSubscription) { $0.build().environment(\.swapRoute, nil) }
                .sheet(isPresented: $choosingHidden) { HiddenSourcesEditor() }
                #if !os(tvOS)
                // Removing it closes the page through `noteSubscriptionChange`.
                .alert(L10n.text("Remove “%@”", offeredRemoval?.title ?? ""),
                       isPresented: Binding(get: { offeredRemoval != nil }, set: { if !$0 { offeredRemoval = nil } }),
                       presenting: offeredRemoval) { entry in
                    Button(L10n.text("Remove"), role: .destructive) { store.removeSubscription(entry) }
                    Button(L10n.text("Cancel"), role: .cancel) {}
                } message: { Text(removalMessage($0)) }
                #endif
                .tvFullScreen(isPresented: $choosingSearched) { SearchSourcesEditor() }
                #if !os(tvOS)
                .sheet(item: $addingToFolder) { SourceFolderPicker(folder: $0) }
                #endif
                #if os(iOS)
                .sheet(isPresented: $addingSubscription) { AddSubscriptionSheet() }
                #endif
                #if !os(tvOS)
                .confirmationDialog(L10n.text("Add to Group"), isPresented: $choosingGroupForSelected, titleVisibility: .visible) {
                    ForEach(store.sourceFolders.folders) { folder in
                        Button(L10n.text("Move to “%@”", folder.name)) {
                            fileChosen(in: folder.id)
                        }
                    }
                    Button(L10n.text("New Group…")) {
                        namingFolder = .new(nil)
                    }
                    if pendingGroupSites.contains(where: { store.sourceFolder(of: $0) != nil }) {
                        Button(L10n.text("Remove from Group"), role: .destructive) {
                            fileChosen(in: nil)
                        }
                    }
                    Button(L10n.text("Cancel"), role: .cancel) { pendingGroupSites = [] }
                }
                .sourceFolderNaming($namingFolder) { newID in
                    // New Group… in a single source's menu names its group in the same alert.
                    guard case .new(.none) = namingFolder, !pendingGroupSites.isEmpty else { return }
                    fileChosen(in: newID)
                }
                // Cancelled: the next new group must not take these sources.
                .onChange(of: namingFolder?.id) { _, id in if id == nil { pendingGroupSites = [] } }
                #endif
                #if DEBUG
                // `-qaArrangeSources 1` opens the editor for screenshots.
                .task {
                    guard UserDefaults.standard.bool(forKey: "qaArrangeSources") else { return }
                    store.setCustomSourceOrder(true)
                    // Let launch settle first: on tvOS a sheet asked for straight away never appeared.
                    try? await Task.sleep(for: .seconds(2))
                    arranging = true
                }
                #endif
            } else if pick == nil, let folder = openFolder {
                // With every subscription off there is no merged config, but the folder still has members.
                emptyFolder(folder)
                    #if !os(tvOS)
                    .sheet(item: $addingToFolder) { SourceFolderPicker(folder: $0) }
                    .sourceFolderNaming($namingFolder)
                    #endif
            } else {
                #if !os(tvOS)
                // Every subscription off: the one opened from its card still offers Turn On.
                if pick == nil, let entry = onlySubscription { ScrollView { emptySubscription(entry, padded: true) } } else {
                    EmptyResults(symbol: "square.grid.2x2", title: L10n.text("No Sources Yet"), message: L10n.text("Add a TVBox subscription from the + on the Sources tab."), fills: true)
                }
                #else
                EmptyResults(symbol: "square.grid.2x2", title: L10n.text("No Sources Yet"), message: L10n.text("Add a TVBox subscription from the + on the Sources tab."), fills: true)
                #endif
            }
        }
        .screenBackdrop()
        .browseSearchable(text: $query, prompt: L10n.text("Find a source"))
        #if os(tvOS)
        .defaultFocus($firstActionFocused, true, priority: .userInitiated)
        #endif
        .modifier(SitesTitle(picking: pick != nil, pickTitle: pickTitle, title: onlyTitle))
        #if DEBUG
        // `-qaSection sites -qaQuery <text>` shows the Sources page's search.
        .task { if pick == nil, QALaunch.section == .sites, let text = UserDefaults.standard.string(forKey: "qaQuery") { query = text } }
        #endif
        #if !os(tvOS)
        .safeAreaInset(edge: .bottom, spacing: 0) { if let chosen = chosenSources { sourceSelectionBar(chosen) } }
        .sheet(item: $naming) { site in
            if let origin = store.subscription?.origin { SourceAliasEditor(site: site, origin: origin) }
        }
        .animation(.smooth(duration: 0.25), value: chosenSources != nil)
        .toolbar {
            // Select, to search or hide many sources at once (#6827): a few sources searched for a while, without
            // ticking them one by one in Sources to Search.
            if pick == nil, store.subscription != nil {
                ToolbarItemGroup(placement: .primaryAction) { selectionButtons }
            }
            // Edit, where people look first to remove a source that stopped working or to bring back one they hid
            // (#669, #704), and for the search order: things seldom changed, kept off the page (#973, #994).
            if pick == nil, chosenSources == nil, let only, let entry = store.subscriptions.first(where: { $0.address == only }) {
                ToolbarItem(placement: .primaryAction) {
                    Button { openSubscription(entry) } label: {
                        Label(L10n.text("Subscription Settings"), systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("sources.subscription.settings")
                    #if os(macOS)
                    .help(L10n.text("Subscription Settings"))
                    #endif
                }
            }
            if pick == nil, chosenSources == nil, let folder = openFolder {
                ToolbarItem(placement: .primaryAction) {
                    Menu { SourceFolderActions(folder: folder, add: { addingToFolder = $0 }) { namingFolder = .rename($0) } } label: {
                        Label(L10n.text("Group"), systemImage: "ellipsis")
                    }
                    .accessibilityIdentifier("sources.group.actions")
                }
            }
            if pick == nil, chosenSources == nil, only == nil, store.subscription != nil {
                ToolbarItem(placement: .primaryAction) {
                    // Short titles: iPadOS draws this menu at a fixed width and wrapped "Hide or Show Sources" onto two lines.
                    Menu {
                        #if os(iOS)
                        Button { addingSubscription = true } label: { Label(L10n.text("Add Subscription"), menuIcon: "plus") }
                            .accessibilityIdentifier("sources.edit.add")
                        #endif
                        Button { choosingHidden = true } label: { Label(L10n.text("Hidden Sources"), menuIcon: "eye.slash") }
                            .accessibilityIdentifier("sources.edit.hidden")
                        Button { choosingSearched = true } label: { Label(L10n.text("Sources to Search"), menuIcon: "checklist") }
                            .accessibilityIdentifier("sources.edit.searched")
                        Button { arranging = true } label: { Label(L10n.text("Custom Search Order"), menuIcon: "arrow.up.arrow.down") }
                            .accessibilityIdentifier("sources.edit.order")
                        #if os(iOS)
                        // A phone's sources two across (#5792), for a subscription of many; iPad and Mac are always
                        // a grid.
                        Toggle(L10n.text("Two Columns"), menuIcon: "square.grid.2x2", isOn: $twoAcross)
                            .accessibilityIdentifier("sources.edit.twoAcross")
                        #endif
                        Toggle(L10n.text("Hide Unchecked Sources"), menuIcon: "circle.dashed", isOn: $hideUnchecked)
                            .accessibilityIdentifier("sources.edit.hideUnchecked")
                        // Only with a group to file into: with none, the switch would hide nothing.
                        if !store.sourceFolders.folders.isEmpty {
                            Toggle(L10n.text("Hide Grouped Sources"), menuIcon: "eye.slash", isOn: $hideGroupedSources)
                                .accessibilityIdentifier("sources.edit.hideGrouped")
                        }
                        // Many subscriptions carry the same source under different names; the duplicates are offered
                        // for hiding at once (#4026).
                        if !duplicateSources.isEmpty {
                            Divider()
                            Button { hideDuplicates() } label: {
                                Label(L10n.text("Hide Duplicate Sources (%lld)", duplicateSources.count), systemImage: "square.on.square.slash")
                            }
                            .accessibilityIdentifier("sources.edit.duplicates")
                        }
                    } label: { Text(L10n.text("Edit")) }
                    .accessibilityIdentifier("sources.edit")
                }
            }
        }
        #endif
        .task(id: store.section) {
            if only == nil, store.section == .sites && !prepared {
                applyDefaultFold()
                prepared = true
            }
        }
        .onChange(of: store.section) { _, new in noteSectionChange(new) }
        .onChange(of: store.subscriptions) { _, _ in noteSubscriptionChange() }
        .onAppear {
            covered = false
            if let only { onlyWasSubscription = onlyWasSubscription || store.subscriptions.contains { $0.address == only } }
            // A subscription's sources opened: it moves to the front of the Sources shelf.
            if pick == nil, let only, let copy = store.documents[only] { SubscriptionUse.note(copy.origin) }
            if leavesForSubscription { dismiss() }
            else { updatePageAvailability() }
        }
        .onDisappear { covered = true }
        .onChange(of: query) { _, new in
            if new.isEmpty { searchFold = [] }
        }
        // Removing a subscription or hiding sources changes what the page shows without touching the groups themselves.
        .onChange(of: store.sourceGroups(includeHidden: false)) { _, _ in updatePageAvailability() }
        .onChange(of: store.sourceFolders.revision) { updatePageAvailability() }
    }

    /// The viewer's own group this page shows on its own, if it is one.
    private var openFolder: SourceFolder? {
        guard let only, only.hasPrefix(SourceGroup.folderID("")) else { return nil }
        return store.sourceFolders.folder(id: String(only.dropFirst(SourceGroup.folderID("").count)))
    }

    /// The page's title when it shows one group: a group of the viewer's own by its current name (it can be renamed
    /// while open), else the group's or its subscription's.
    private var onlyTitle: String? {
        guard let only else { return nil }
        if let folder = openFolder { return folder.name }
        return store.sourceGroups(includeHidden: false).first { $0.id == only }.map { L10n.text($0.title) }
            ?? store.subscriptions.first { $0.address == only }?.name
    }

    /// Leaves a page that has nothing left to show: a group of the viewer's own once it is deleted (an emptied one stays,
    /// with a note on how to fill it), or a subscription's page once every source moved out of it or was hidden.
    private func updatePageAvailability() {
        guard !leavingEmptyPage, !covered, pick == nil, let only else { return }
        if only.hasPrefix(SourceGroup.folderID("")) {
            if store.subscription != nil, openFolder == nil {
                leavingEmptyPage = true
                dismiss()
            }
        } else if onlyWasSubscription, store.documents[only] != nil, leavesWhenEmpty,
                  !store.sourceGroups(includeHidden: true).contains(where: { $0.id == only }) {
            leavingEmptyPage = true
            dismiss()
        }
    }

    /// A group of the viewer's own with no sources yet: how to fill it, and (not on Apple TV, where a sheet over a pushed
    /// page never settles, #272) the picker that adds several at once.
    @ViewBuilder private func emptyFolder(_ folder: SourceFolder) -> some View {
        // Sources filed from a turned-off subscription are in the group but show nowhere until it is back on
        // (#7886); saying the group is empty left the viewer unable to tell the filing had worked (#8077).
        let filed = store.sourceFolderKeys(folder.id).count
        #if os(tvOS)
        EmptyResults(symbol: "folder",
                     title: filed == 0 ? L10n.text("No Sources in This Group") : L10n.text("%lld sources", filed),
                     message: filed == 0 ? L10n.text("Choose this group when you add a source, or move a source in from its menu.")
                         : L10n.text("These sources are in this group, but none can show right now — a subscription may be turned off, or a source hidden. They stay filed here and show again when their subscription is back on."))
        #else
        EmptyResults(symbol: "folder",
                     title: filed == 0 ? L10n.text("No Sources in This Group") : L10n.text("%lld sources", filed),
                     message: filed == 0 ? L10n.text("Add sources here, choose this group when you add a source, or move a source in from its menu.")
                         : L10n.text("These sources are in this group, but none can show right now — a subscription may be turned off, or a source hidden. They stay filed here and show again when their subscription is back on."),
                     action: L10n.text("Add Sources…"), actionSymbol: "folder.badge.plus") { addingToFolder = folder }
            .accessibilityIdentifier("sources.group.empty")
        #endif
    }

    /// A new group for `site`: named in an alert, or on Apple TV, where an alert over a pushed page never settles
    /// (#272), named for the viewer; it can be renamed from its card on the Sources tab.
    private func newFolder(_ site: Site) {
        #if os(tvOS)
        store.newSourceFolder(named: store.sourceFolders.unusedName(L10n.text("New Group")), with: site)
        #else
        namingFolder = .new(site)
        #endif
    }

    /// The page's subscription was switched off or removed (#4036), so the page would be blank. On iPhone, iPad and Mac a
    /// subscription's card always opens here, so one that's off stays and says so, with Turn On; only removing it leaves.
    private var leavesForSubscription: Bool {
        guard let only, onlyWasSubscription else { return false }
        #if os(tvOS)
        return store.subscriptions.first(where: { $0.address == only })?.enabled != true
        #else
        return !store.subscriptions.contains { $0.address == only }
        #endif
    }

    /// After the viewer hid sources on a subscription's own page: with none of its sources left showing, offer to remove
    /// it (#5616). A source only pinned or filed in a group still shows, so moving the last one away never asks.
    private func offerRemoval() {
        guard pick == nil, let entry = onlySubscription, entry.enabled, hidesEverySource(of: entry) else { return }
        offeredRemoval = entry
    }
    private func hidesEverySource(of entry: SubscriptionEntry) -> Bool {
        guard let config = store.subscription else { return false }
        return store.hiddenSources.containsAll(config.sites.filter { store.subscriptionEntry(of: $0)?.address == entry.address },
                                               origin: config.origin)
    }
    private func removalMessage(_ entry: SubscriptionEntry) -> String {
        let question = L10n.text("All sources in this subscription are hidden. Remove this subscription?")
        guard store.documents[entry.address]?.lives.isEmpty == false else { return question }
        return question + "\n\n" + L10n.text("Its live playlists are removed with it.")
    }

    /// The subscription this page shows alone, if it shows one.
    private var onlySubscription: SubscriptionEntry? {
        guard let only else { return nil }
        return store.subscriptions.first { $0.address == only }
    }

    #if !os(tvOS)
    /// A subscription's page with no sources to list: it's off (Turn On), or on with none loaded, failed, or every source
    /// filed into the viewer's groups or hidden (Refresh, and the reason when it failed). A subscription that carries
    /// live playlists lists those instead (#8344): a live-only subscription's page said "No Sources Yet" and offered
    /// no way to its channels, though Now Watching showed them.
    @ViewBuilder private func emptySubscription(_ entry: SubscriptionEntry, padded: Bool = false) -> some View {
        if !entry.enabled {
            EmptyResults(symbol: "pause.circle", title: L10n.text("Turned Off"),
                         message: L10n.text("Turn this subscription on to see its sources."),
                         action: L10n.text("Turn On"), actionSymbol: "play.circle") {
                Task { await store.setSubscription(entry, enabled: true) }
            }
            .disabled(store.importing)
            .accessibilityIdentifier("sources.subscription.off")
        } else if let document = store.documents[entry.address], entry.liveEnabled, !document.lives.isEmpty {
            VStack(alignment: .leading, spacing: Layout.cardSpacing) {
                HStack(spacing: 8) {
                    Text(L10n.text("Live Playlists")).font(.headline).lineLimit(1)
                    Text("\(document.lives.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                ForEach(document.lives.indices, id: \.self) { index in
                    let source = document.lives[index]
                    RouteLink { ChannelListView(source: source) } label: {
                        HStack(spacing: 14) {
                            SettingsIcon(symbol: "dot.radiowaves.left.and.right", tint: .red, size: 40)
                            Text(source.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contentPanel(cornerRadius: 22)
                    .accessibilityIdentifier("sources.subscription.live.\(index)")
                }
                // The sources are still missing for a reason worth saying; a live-only subscription has none to miss.
                if let error = store.subscriptionErrors[entry.address] {
                    Text(error).font(.subheadline).foregroundStyle(.secondary)
                } else if !document.sites.isEmpty, !entry.sitesEnabled {
                    Text(L10n.text("This subscription's sources are turned off.")).font(.subheadline).foregroundStyle(.secondary)
                    Button { store.setSubscriptionPart(entry, sites: true) } label: {
                        Label(L10n.text("Turn On"), systemImage: "play.circle").padding(.horizontal, 8)
                    }
                    .controlButton()
                    .disabled(store.importing)
                    .accessibilityIdentifier("sources.subscription.sites.on")
                } else if !document.sites.isEmpty {
                    Text(L10n.text("Its sources haven't loaded, or they're all in your groups or hidden."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Button { Task { await store.refreshSubscription(entry) } } label: {
                    Label(L10n.text("Refresh"), systemImage: "arrow.clockwise").padding(.horizontal, 8)
                }
                .controlButton()
                .disabled(store.importing)
            }
            .padding(padded ? Layout.gutter : 0)
            .frame(maxWidth: Layout.maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("sources.subscription.live")
        } else if let document = store.documents[entry.address], !document.sites.isEmpty, !entry.sitesEnabled {
            EmptyResults(symbol: "pause.circle", title: L10n.text("Turned Off"),
                         message: L10n.text("This subscription's sources are turned off."),
                         action: L10n.text("Turn On"), actionSymbol: "play.circle") { store.setSubscriptionPart(entry, sites: true) }
                .disabled(store.importing)
                .accessibilityIdentifier("sources.subscription.sites.off")
        } else if let document = store.documents[entry.address], document.sites.isEmpty, !document.lives.isEmpty, !entry.liveEnabled {
            EmptyResults(symbol: "pause.circle", title: L10n.text("Turned Off"),
                         message: L10n.text("This subscription's live playlists are turned off."),
                         action: L10n.text("Turn On"), actionSymbol: "play.circle") { store.setSubscriptionPart(entry, live: true) }
                .disabled(store.importing)
                .accessibilityIdentifier("sources.subscription.live.off")
        } else {
            EmptyResults(symbol: "square.grid.2x2", title: L10n.text("No Sources Yet"),
                         message: store.subscriptionErrors[entry.address]
                            ?? L10n.text("Its sources haven't loaded, or they're all in your groups or hidden."),
                         action: L10n.text("Refresh")) {
                Task { await store.refreshSubscription(entry) }
            }
            .disabled(store.importing)
            .accessibilityIdentifier("sources.subscription.empty")
        }
    }
    #endif

    /// Apple TV leaves a subscription's page once it has nothing to list; elsewhere the page stays and says why.
    #if os(tvOS)
    private let leavesWhenEmpty = true
    #else
    private let leavesWhenEmpty = false
    #endif

    /// The page of the subscription a source came from (#1064): a source that stopped working is turned off or removed
    /// with its subscription there, without going to Settings and finding it.
    private func openSubscription(_ entry: SubscriptionEntry) {
        let route = Route {
            #if os(tvOS)
            return AnyView(TVSubscriptionPage(entry: entry))
            #else
            return AnyView(SubscriptionDetailView(entry: entry))
            #endif
        }
        if let openRoute { openRoute(route) } else { openedSubscription = route }
    }

    #if os(tvOS)
    /// The Add Subscription page, opened from the Sources page without going to Settings (#2694).
    private func openAddSubscription() {
        let route = Route { AnyView(TVAddSubscriptionPage()) }
        if let openRoute { openRoute(route) } else { openedSubscription = route }
    }
    #endif

    /// A group's sources under a summary of how they answer: one grouped list on a phone, a grid of cards on an iPad or
    /// a Mac, where the summary is one wide row above the grid (Apple TV has neither).
    private func groupSites(_ group: SourceGroup, config: Subscription, all: AllSites, groups: [SourceGroup]) -> some View {
        VStack(alignment: .leading, spacing: Layout.cardSpacing) {
            #if os(tvOS)
            siteGrid(group, group.sites, config: config, all: all)
            #else
            let filtering = pick == nil && query.isEmpty
            if filtering {
                SourceHealthSummary(sites: group.sites, totalCount: store.sourceCount(in: group), filter: $healthFilter, wide: !listed)
                    .onGeometryChange(for: KeepsScrollPosition.Lead.self) { [id = group.id] in .init(id: id, height: $0.size.height) } action: { summary = $0 }
            }
            let shown = filtering ? group.sites.filter(matchesHealth) : group.sites
            if filtering, hidesUnchecked, healthFilter == nil, shown.isEmpty, !group.sites.isEmpty {
                EmptyResults(symbol: "eye.slash", title: L10n.text("Unchecked Sources Are Hidden"),
                             message: L10n.text("None of the sources here has been checked yet, and Hide Unchecked Sources is on."),
                             action: L10n.text("Show Unchecked Sources"), actionSymbol: "eye") { hideUnchecked = false }
                    .accessibilityIdentifier("sources.unchecked.show")
            } else if listed {
                #if os(iOS)
                // A subscription's own page is always the list: Two Columns is All Sources' choice, and its switch isn't
                // on this page, so a subscription opened from its card can't land in a grid with no way back.
                if twoAcross, only == nil {
                    // Two fixed columns rather than `Layout.cardColumns`: its 280-point minimum leaves a phone one
                    // column, which is the list this choice is for (#5792).
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(shown) { site in siteButton(site, group: group, config: config, all: all, compact: true) }
                    }
                } else {
                    SiteList(sites: shown) { site in siteButton(site, group: group, config: config, all: all, inList: true) }
                }
                #endif
            } else {
                siteGrid(group, shown, config: config, all: all)
            }
            #endif
        }
        #if os(iOS)
        // Swiping the sources sideways moves along the chips above (#1052). Not while picking.
        .background { if pick == nil, query.isEmpty, groups.count > 1 { groupSwipe(groups) } }
        #endif
        #if !os(tvOS)
        // Another group starts unfiltered.
        .onChange(of: group.id) { healthFilter = nil }
        #endif
    }

    #if os(macOS)
    /// The Mac always lays sources out as a grid.
    private let listed = false
    #endif

    private func siteGrid(_ group: SourceGroup, _ shown: [Site], config: Subscription, all: AllSites) -> some View {
        LazyVGrid(columns: Layout.cardColumns, spacing: Layout.cardSpacing) {
            ForEach(shown) { site in siteButton(site, group: group, config: config, all: all) }
        }
    }

    /// Every source of the page in order, with the names more than one of them carries.
    private struct AllSites {
        let sites: [Site]
        let duplicatedNames: Set<String>
        init(_ sites: [Site]) {
            var seen: Set<String> = [], duplicated: Set<String> = []
            for site in sites where !seen.insert(site.name).inserted { duplicated.insert(site.name) }
            self.sites = sites
            duplicatedNames = duplicated
        }
    }

    /// Names the subscription on a card when two or more sources in the list share the same name (#11475).
    private func duplicateSubscriptionLabel(for site: Site, in group: SourceGroup, duplicatedNames: Set<String>) -> String? {
        if case .subscription = group.kind { return nil }
        guard duplicatedNames.contains(site.name),
              let entry = store.subscriptionEntry(of: site, in: group) else { return nil }
        let trimmed = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? (URL(string: entry.address)?.host ?? entry.address) : trimmed
    }

    /// A source's button: picks it when picking, otherwise opens it, with its menu.
    @ViewBuilder
    private func siteButton(_ site: Site, group: SourceGroup, config: Subscription, all: AllSites, inList: Bool = false, compact: Bool = false) -> some View {
        let subLabel = duplicateSubscriptionLabel(for: site, in: group, duplicatedNames: all.duplicatedNames)
        if let pick {
            Button { pick(site); dismiss() } label: { SiteCard(site: site, namesEngine: group.kind != .builtIn, chosen: site.key == picked, inList: inList, compact: compact, subscriptionLabel: subLabel) }.tileButton()
                .accessibilityAddTraits(site.key == picked ? .isSelected : [])
                .focused($focusedSite, equals: site.key)
                .id(site.key)
                .onAppear { if site.key == picked { pickedShown = true } }
        } else if let chosen = chosenSourcesOrNil {
            let selected = chosen.contains(site.key)
            Button {
                if selected { chosenSourcesOrNil?.remove(site.key) } else { chosenSourcesOrNil?.insert(site.key) }
            } label: { SiteCard(site: site, dimmed: group.kind == .hidden, inList: inList, compact: compact, selection: selected, subscriptionLabel: subLabel) }
                .tileButton()
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("source.select." + site.key)
        } else {
            RouteLink { SiteView(site: site, origin: config.origin, jarURL: config.spiderURL) } label: { SiteCard(site: site, dimmed: group.kind == .hidden, inList: inList, compact: compact, subscriptionLabel: subLabel) }.tileButton()
                .contextMenu {
                    PinSourceButton(site: site, origin: config.origin)
                    // One set of moves per menu, for the order this group shows: the Pinned group is in pin order,
                    // the others in the viewer's own order. Both sets in one menu read as "Move to Top" twice.
                    if group.kind == .pinned { MovePinnedSourceButton(site: site, origin: config.origin) }
                    WatchNowRowButton(site: site, origin: config.origin)
                    DiscoverSourceRowButton(site: site, origin: config.origin)
                    HideSourceButton(site: site, origin: config.origin) { offerRemoval() }
                    SourceHistoryMenu(site: site, origin: config.origin)
                    #if !os(tvOS)
                    SourceAliasButton(site: site) { naming = $0 }
                    #endif
                    SourceMediaKindMenu(site: site, origin: config.origin)
                    SourceFolderMenu(site: site, newFolder: newFolder)
                    if site.isTelegram { TelegramPromosButton(site: site) }
                    if store.sourceOrder.enabled, group.kind != .pinned { MoveSourceButtons(site: site, sites: all.sites) }
                    // The drag-and-drop order editor exists, but only under Edit (and a card on tvOS),
                    // so a viewer long-pressing a source only ever saw left/right (#3148).
                    Button { arranging = true } label: {
                        Label(L10n.text("Arrange Sources"), menuIcon: "arrow.up.arrow.down")
                    }
                    .accessibilityIdentifier("source.arrange." + site.key)
                    if let entry = store.subscriptionEntry(of: site, in: group) {
                        Button { openSubscription(entry) } label: {
                            Label(L10n.text("Open Subscription"), menuIcon: "list.bullet.rectangle")
                        }
                        .accessibilityIdentifier("source.subscription." + site.key)
                    }
                }
        }
    }

    #if os(tvOS)
    private func shown(_ groups: [SourceGroup]) -> [SourceGroup] { groups }
    /// Apple TV doesn't select; its Sources to Search page ticks sources.
    private var chosenSourcesOrNil: Set<String>? { get { nil } nonmutating set {} }
    #else
    private var chosenSourcesOrNil: Set<String>? {
        get { chosenSources }
        nonmutating set { chosenSources = newValue }
    }

    /// Whether `site` passes the active health filter or Hide Unchecked Sources switch (#4016).
    private func matchesHealth(_ site: Site) -> Bool {
        let status = store.health(of: site)
        if let healthFilter { return status == healthFilter }
        return !hidesUnchecked || status != .unknown
    }
    /// Only on All Sources, whose Edit menu has the switch: a new subscription opened from its card has nothing but
    /// unchecked sources, and its page has no switch to bring them back.
    private var hidesUnchecked: Bool { hideUnchecked && only == nil }

    /// Hide Grouped Sources (#11564), on All Sources alone, whose Edit menu has the switch: a
    /// subscription's own page and a search still show every source, grouped or not, so the one
    /// being looked for is never the one hidden. Picking a source is not organizing either.
    private func hidingGrouped(_ groups: [SourceGroup]) -> [SourceGroup] {
        guard hideGroupedSources, pick == nil, only == nil, query.isEmpty else { return groups }
        let grouped = Set(store.sourceFolders.folders.flatMap { store.sourceFolderKeys($0.id) })
        return SourceGroups.hidingGrouped(groups, groupedKeys: grouped) { site in
            guard let origin = site.provenance?.origin ?? store.subscription?.origin else { return "" }
            return SourceFolders.key(site, origin: origin)
        }
    }

    /// The sources the page shows now: the ones Select All chooses.
    private var selectableSites: [Site] {
        let groups = shown(hidingGrouped(store.sourceGroups(includeHidden: false).filtered(by: query, groupText: store.subscriptionNotes).filter { only == nil || $0.id == only }))
        var seen = Set<String>()
        return groups.flatMap { group in
            group.sites.filter { site in
                (!query.isEmpty || matchesHealth(site)) && seen.insert(site.key).inserted
            }
        }
    }

    /// Select; while selecting, Select All (or Deselect All) and Done.
    @ViewBuilder private var selectionButtons: some View {
        if let chosen = chosenSources {
            let keys = Set(selectableSites.map(\.key))
            let everything = !keys.isEmpty && chosen.isSuperset(of: keys)
            Button(L10n.text(everything ? "Deselect All" : "Select All")) { chosenSources = everything ? chosen.subtracting(keys) : chosen.union(keys) }
                .accessibilityIdentifier("sources.selectAll")
            Button(L10n.text("Done")) { withAnimation(.smooth(duration: 0.25)) { chosenSources = nil } }
                .fontWeight(.semibold)
                .accessibilityIdentifier("sources.done")
        } else {
            Button(L10n.text("Select")) { withAnimation(.smooth(duration: 0.25)) { chosenSources = [] } }
                .accessibilityIdentifier("sources.select")
        }
    }

    /// Search On, Search Off and Hide (Show, when every chosen source is hidden) for the chosen sources. Searching
    /// only a few for a while is turning the rest off (#6827); Sources to Search shows the same ticks.
    private func sourceSelectionBar(_ chosen: Set<String>) -> some View {
        let config = store.subscription
        let sites = config.map { config in config.sites.filter { chosen.contains($0.key) } } ?? []
        let allHidden = !sites.isEmpty && config.map { config in sites.allSatisfy { store.hiddenSources.contains($0, origin: config.origin) } } == true
        return SelectionActionBar(actions: [
            .init(title: L10n.text("Search On"), identifier: "sources.selected.searchOn") {
                if let origin = config?.origin { store.searchSources.set(sites, origin: origin, included: true) }
            },
            .init(title: L10n.text("Search Off"), identifier: "sources.selected.searchOff") {
                if let origin = config?.origin { store.searchSources.set(sites, origin: origin, included: false) }
            },
            .init(title: L10n.text(allHidden ? "Show" : "Hide"), identifier: "sources.selected.hide") {
                guard let origin = config?.origin else { return }
                store.hiddenSources.setHidden(sites, origin: origin, hidden: !allHidden)
                withAnimation(.smooth(duration: 0.25)) { chosenSources = nil }
                if !allHidden { offerRemoval() }
            },
            .init(title: L10n.text("Group"), identifier: "sources.selected.group") {
                pendingGroupSites = sites
                choosingGroupForSelected = true
            },
        ], disabled: sites.isEmpty)
    }

    /// Files the chosen sources in the group `id`, or back in their subscriptions for nil, and ends selecting (#9248).
    private func fileChosen(in id: String?) {
        store.moveSources(pendingGroupSites, toFolder: id)
        pendingGroupSites = []
        withAnimation(.smooth(duration: 0.25)) { chosenSources = nil }
    }

    /// Narrows the picker to one kind of source. While it does, the button says which.
    private func sourceKindMenu(_ kinds: [RecommendationSourceKind], selection: RecommendationSourceKind?) -> some View {
        Menu {
            Picker(L10n.text("Source Type"), selection: Binding(get: { selection }, set: { kind in
                withAnimation(ContinuousMotion.rows) { kindFilter = kind }
            })) {
                Label(L10n.text("All"), menuIcon: "square.grid.2x2").tag(RecommendationSourceKind?.none)
                ForEach(kinds, id: \.self) { kind in
                    Label(kind.title, menuIcon: kind.symbol).tag(Optional(kind))
                }
            }
            .pickerStyle(.inline)
        } label: {
            if let selection {
                // A bar shows a label's icon alone, so the two are side by side by hand.
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease")
                    Text(selection.title).lineLimit(1)
                }
            } else {
                Label(L10n.text("Source Type"), systemImage: "line.3.horizontal.decrease")
            }
        }
        .accessibilityLabel(L10n.text("Source Type"))
        .accessibilityValue(selection?.title ?? L10n.text("All"))
        .accessibilityIdentifier("sources.types")
        #if os(macOS)
        .help(L10n.text("Source Type"))
        #endif
    }

    /// Every group at once, for a viewer with more than the row shows (#8421, #6528): it opens from the row's end.
    private func allGroupsMenu(_ groups: [SourceGroup]) -> some View {
        Menu {
            Picker(L10n.text("Group"), selection: Binding(get: { current(groups) }, set: { choose($0) })) {
                ForEach(groups) { group in
                    Text(verbatim: "\(L10n.text(group.title))  \(group.sites.count)").tag(group.id)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                .glassSurface(.regular.interactive(), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.text("Group"))
        .accessibilityIdentifier("sources.groups.all")
    }

    /// The group the chips have chosen, or every group's matches while searching.
    private func shown(_ groups: [SourceGroup]) -> [SourceGroup] {
        guard query.isEmpty else { return groups }
        let id = current(groups)
        return groups.filter { $0.id == id }
    }

    /// The chosen group, else the one holding the source being replaced, else the first.
    private func current(_ groups: [SourceGroup]) -> String {
        if let group, groups.contains(where: { $0.id == group }) { return group }
        if let picked, let holding = groups.first(where: { $0.sites.contains { $0.key == picked } }) { return holding.id }
        return groups.first?.id ?? ""
    }

    @ViewBuilder
    private func groupChips(_ groups: [SourceGroup]) -> some View {
        #if os(tvOS)
        sourceGroupStrip(groups)
        #else
        if pick != nil {
            HStack(spacing: 8) {
                sourceGroupStrip(groups)
                if groups.count > 3 { allGroupsMenu(groups) }
            }
        } else {
            sourceGroupStrip(groups)
        }
        #endif
    }

    private func sourceGroupStrip(_ groups: [SourceGroup]) -> some View {
        let subscriptions = groups.filter { if case .subscription = $0.kind { true } else { false } }.map(\.id)
        return SourceStrip(items: groups.map { .init(id: $0.id, name: L10n.text($0.title), count: pick == nil ? store.sourceCount(in: $0) : $0.sites.count) },
                           selection: current(groups), select: { choose($0) }, actions: pick != nil ? nil : { id in
            // A subscription's chip moves it along, as dragging its header did: earlier subscriptions win duplicates.
            let index = subscriptions.firstIndex(of: id)
            if let folder = groups.first(where: { $0.id == id })?.folderID.flatMap(store.sourceFolders.folder(id:)) {
                return AnyView(SourceFolderActions(folder: folder, add: { addingToFolder = $0 }) { namingFolder = .rename($0) })
            }
            return AnyView(Group {
                // One place at a time, or straight to an end: a new group at the back of a few hundred
                // chips otherwise takes a few hundred taps to bring forward (#5008, #6648). The ends
                // only show where they move further than the one-place buttons beside them.
                if let index, index > 1 {
                    Button(L10n.text("Move to Top")) { store.moveSourceGroup(id, toFront: true, includeHidden: false) }
                }
                if let index, index > 0 {
                    Button(L10n.text("Move Left")) { store.moveSourceGroup(id, by: -1, includeHidden: false) }
                }
                if let index, index < subscriptions.count - 1 {
                    Button(L10n.text("Move Right")) { store.moveSourceGroup(id, by: 1, includeHidden: false) }
                }
                if let index, index < subscriptions.count - 2 {
                    Button(L10n.text("Move to Bottom")) { store.moveSourceGroup(id, toFront: false, includeHidden: false) }
                }
            })
        })
        .scrollClipDisabled(pick == nil)
        .accessibilityIdentifier("sources.groups")
    }

    private func choose(_ id: String) {
        // The viewer is choosing now: the list stops looking for the current source, which pulled it away (#11847).
        pickedShown = true
        if pick == nil { group = id } else { withAnimation(ContinuousMotion.rows) { group = id } }
        if pick == nil { UserDefaults.standard.set(id, forKey: Self.groupKey) }
    }

    #if os(iOS)
    /// A sideways swipe over the sources picks the next chip (leftwards) or the previous one (rightwards), in the
    /// chips' order (#1052). On iOS 26 a swipe to the right on the first chip goes back, as it does on other pages.
    private func groupSwipe(_ groups: [SourceGroup]) -> some View {
        let ids = groups.map(\.id)
        let index = ids.firstIndex(of: current(groups)) ?? 0
        return GroupSwipe(canGo: { ids.indices.contains(index + $0) }, go: { step in
            guard ids.indices.contains(index + step) else { return }
            withAnimation(.snappy(duration: 0.3)) { choose(ids[index + step]) }
            swipes += 1
        }, back: { dismiss() })
    }
    #endif

    @ViewBuilder
    private func groupHeader(_ group: SourceGroup) -> some View {
        if !query.isEmpty {
            HStack(spacing: 8) {
                Text(L10n.text(group.title)).font(.headline).lineLimit(1)
                Text("\(group.sites.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
    #endif

    #if os(tvOS)
    @ViewBuilder
    private func groupHeader(_ group: SourceGroup) -> some View {
        let open = !folded.contains(group.id)
        let header = Button {
            withAnimation(.snappy(duration: 0.3)) {
                // A search opens every group for the moment; only the page's own fold is kept.
                if !query.isEmpty {
                    if open { searchFold.insert(group.id) } else { searchFold.remove(group.id) }
                } else if open { collapsed.insert(group.id) } else { collapsed.remove(group.id) }
            }
            if pick == nil && query.isEmpty { UserDefaults.standard.set(collapsed.sorted(), forKey: Self.foldKey) }
        } label: {
            HStack(spacing: 8) {
                Text(L10n.text(group.title)).font(.headline).lineLimit(1)
                Text("\(pick == nil && query.isEmpty ? store.sourceCount(in: group) : group.sites.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 8)
                // One chevron that turns, rather than two symbols swapped.
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("sources.group." + SourceLists.accessibilityID(group.id))
        header
    }
    #endif

    /// The page as the viewer last left it: every group open unless they folded it.
    private func applyDefaultFold() {
        collapsed = pick == nil ? Self.savedFold : []
        searchFold = []
    }
}

#if os(iOS)
/// The Sources page's sideways swipe (#1052): a UIKit pan on the page's own scroll view, because a SwiftUI drag on the
/// cards stopped the page scrolling (iOS 18 and later). It begins only for a clearly sideways swipe that starts on the
/// cards, away from the left edge (Back) and from anything that scrolls sideways; once it begins, the card under the
/// finger is not opened. Being a pan under the finger, it turns off iOS 26's swipe back from anywhere on the cards, so
/// on the first chip a swipe to the right goes back itself.
private struct GroupSwipe: UIViewRepresentable {
    /// Whether there is a chip that way: +1 the next, -1 the previous.
    var canGo: (Int) -> Bool
    var go: (Int) -> Void
    /// Leaves the page, as iOS 26's swipe back would.
    var back: () -> Void

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) { anchor.canGo = canGo; anchor.go = go; anchor.back = back }
    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.detach() }

    final class Anchor: UIView {
        var canGo: (Int) -> Bool = { _ in false }
        var go: (Int) -> Void = { _ in }
        var back: () -> Void = {}
        private weak var pan: UIPanGestureRecognizer?
        private lazy var rules = Rules(anchor: self)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            guard let scroll = view else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
            pan.delegate = rules
            scroll.addGestureRecognizer(pan)
            self.pan = pan
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
        }

        /// Only marks out the cards; touches go to them.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        @objc private func swiped(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, let window else { return }
            let moved = pan.translation(in: window), speed = pan.velocity(in: window).x
            guard abs(moved.x) > 2 * abs(moved.y), abs(moved.x) > 80 || (abs(moved.x) > 50 && abs(speed) > 600) else { return }
            let step = moved.x < 0 ? 1 : -1
            if canGo(step) {
                go(step)
            } else if step < 0, #available(iOS 26.0, *) {
                // iOS 26 goes back on a swipe to the right from anywhere, but not where a pan of the page's own (this
                // one) lies under the finger: past the first chip, the swipe does it instead.
                back()
            }
        }
    }

    /// When the swipe may begin. Apart from the view, whose own `gestureRecognizerShouldBegin` is UIKit's.
    final class Rules: NSObject, UIGestureRecognizerDelegate {
        private weak var anchor: Anchor?
        init(anchor: Anchor) { self.anchor = anchor }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let anchor, let window = anchor.window, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: window)
            guard abs(velocity.x) > 2 * abs(velocity.y), anchor.bounds.contains(pan.location(in: anchor)),
                  pan.location(in: window).x > 32 else { return false }
            // Every sideways swipe is taken, even past the last chip, so the card it ends on doesn't open.
            return true
        }

        /// Not from a row that scrolls sideways (none on the page today, but a strip there would keep its own swipe).
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view, current !== recognizer.view {
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                view = current.superview
            }
            return true
        }

    }
}

/// Scrolls Arrange Sources (and Arrange Songs, #7862: a list built the same way, its rows in the last section) while a
/// source being dragged is held at the top or bottom edge (#3033). The list's own
/// edge scrolling often never started after a quick drag: from a row partway down the list, or with the finger
/// stopped below the last row, over the Reset bar, the list stayed where it was however long the source was held.
/// UIKit's own scrolling, when it does start, is left alone.
struct ReorderAutoscroll: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) {}

    final class Anchor: UIView {
        /// Finds the list around it. The follower stays on the list (it goes with it) after this row scrolls away.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is UICollectionView) { view = current.superview }
            guard let list = view as? UICollectionView,
                  !(list.gestureRecognizers ?? []).contains(where: { $0 is Follower }) else { return }
            list.addGestureRecognizer(Follower(list: list))
        }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    }

    /// Notes a touch that starts on a source row's handle, then fails at once: it never takes or holds up a touch.
    final class Follower: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private weak var list: UICollectionView?
        private var touch: UITouch?
        private var link: CADisplayLink?
        private var started: CFTimeInterval?
        /// Since when the finger has been in the edge.
        private var heldSince: CFTimeInterval?
        /// Where the list was left last frame. Moved since, UIKit is scrolling it itself, and this waits.
        private var seen: CGFloat?

        init(list: UICollectionView) {
            self.list = list
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            defer { state = .failed }
            guard link == nil, touches.count == 1, let first = touches.first, let list else { return }
            // The sources are the list's last section, below the switch; their handles are at the trailing edge.
            let point = first.location(in: list)
            guard list.numberOfSections > 1, let row = list.indexPathForItem(at: point), row.section == list.numberOfSections - 1,
                  list.effectiveUserInterfaceLayoutDirection == .rightToLeft ? point.x < 64 : point.x > list.bounds.width - 64
            else { return }
            touch = first
            started = nil
            heldSince = nil
            seen = nil
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        private func stop() {
            link?.invalidate()
            link = nil
            touch = nil
        }

        /// Where the finger is while a drag has it. The drag takes the touch over (it ends as cancelled), and from then
        /// on the list's drag and drop recognizers follow the finger; none is busy once the source is dropped.
        private func dragLocation(in list: UICollectionView) -> CGPoint? {
            let busy = list.gestureRecognizers?.first { recognizer in
                (recognizer.state == .began || recognizer.state == .changed) && recognizer !== list.panGestureRecognizer
                    && recognizer !== list.pinchGestureRecognizer && !(recognizer is Follower)
            }
            return busy?.location(in: list)
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let list, let touch, touch.phase != .ended else { stop(); return }
            let now = link.timestamp
            if started == nil { started = now }
            // Until the drag takes over the touch, there is nothing to do; a touch that never becomes one ends.
            guard touch.phase == .cancelled else { return }
            guard let finger = dragLocation(in: list) else {
                if now - (started ?? now) > 1 { stop() }
                return
            }
            let inset = list.adjustedContentInset, offset = list.contentOffset.y
            defer { seen = list.contentOffset.y }
            // UIKit scrolling the list itself: leave it be, and wait again once it stops.
            if let seen, abs(seen - offset) > 0.5 { heldSince = nil; return }
            let y = finger.y - offset, top = inset.top, bottom = list.bounds.height - inset.bottom, zone: CGFloat = 56
            let depth = y > bottom - zone ? min(1, (y - (bottom - zone)) / zone) : y < top + zone ? -min(1, (top + zone - y) / zone) : 0
            guard depth != 0 else { heldSince = nil; return }
            // A moment in the edge first, so passing through it doesn't scroll.
            guard let since = heldSince else { heldSince = now; return }
            guard now - since > 0.3 else { return }
            let lowest = -inset.top, highest = max(lowest, list.contentSize.height + inset.bottom - list.bounds.height)
            let next = min(highest, max(lowest, offset + depth * 900 * CGFloat(link.targetTimestamp - now)))
            guard abs(next - offset) > 0.01 else { return }
            list.contentOffset.y = next
        }
    }
}
#endif

#if !os(tvOS)
/// The Sources page's search finds sources by name. Few remember a source's name, so this row takes the words to
/// Search, which looks through every source for the video (#974).
private struct SearchVideosRow: View {
    let query: String
    var scope: SubscriptionSearchScope? = nil
    @Environment(Store.self) private var store
    @Environment(\.dismissSearch) private var dismissSearch
    var body: some View {
        Button {
            // The words go to Search, so the Sources page leaves its search, as after Cancel. Left in search mode it
            // had no back button and no swipe back: coming back to Sources from Search, there was no way out but
            // Cancel (#2792).
            let words = query
            dismissSearch()
            store.searchVideos(words, within: scope)
        } label: {
            HStack(spacing: 14) {
                IconTile(symbol: "magnifyingglass", tint: Brand.accent, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("Search for \u{201C}%@\u{201D}", query)).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    Text(L10n.text(scope == nil ? "Videos from every source" : "Videos from this subscription only")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contentPanel(cornerRadius: 22)
        .accessibilityIdentifier(scope == nil ? "sources.searchVideos" : "sources.searchVideos.subscription")
    }
}

/// The Sources library's matches for a source's name (#3668): with hundreds of sources across a dozen subscriptions,
/// finding one meant opening each subscription. Every group with a match, open, as the Sources page's own search
/// shows them; hidden sources stay in theirs, dimmed. The first row looks for the videos instead (#974).
struct SourceSearchMatches: View {
    let query: String
    @Environment(Store.self) private var store
    /// The source whose name and note are being edited (#7202).
    @State private var naming: Site?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        let groups = store.listedSourceGroups().filtered(by: query, groupText: store.subscriptionNotes)
        VStack(alignment: .leading, spacing: Layout.cardSpacing) {
            SearchVideosRow(query: query)
            if groups.isEmpty {
                Text(L10n.text("No Matching Sources")).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
            }
            if let config = store.subscription {
                ForEach(groups) { group in
                    HStack(spacing: 8) {
                        Text(L10n.text(group.title)).font(.headline).lineLimit(1)
                        Text("\(group.sites.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    sites(group, config: config)
                }
            }
        }
        .accessibilityIdentifier("sources.matches")
        .sheet(item: $naming) { site in
            if let origin = store.subscription?.origin { SourceAliasEditor(site: site, origin: origin) }
        }
    }

    @ViewBuilder private func sites(_ group: SourceGroup, config: Subscription) -> some View {
        #if os(iOS)
        if sizeClass == .compact {
            SiteList(sites: group.sites) { site in link(site, group: group, config: config, inList: true) }
        } else {
            grid(group, config: config)
        }
        #else
        grid(group, config: config)
        #endif
    }

    private func grid(_ group: SourceGroup, config: Subscription) -> some View {
        LazyVGrid(columns: Layout.cardColumns, spacing: Layout.cardSpacing) {
            ForEach(group.sites) { site in link(site, group: group, config: config, inList: false) }
        }
    }

    private func link(_ site: Site, group: SourceGroup, config: Subscription, inList: Bool) -> some View {
        RouteLink { SiteView(site: site, origin: config.origin, jarURL: config.spiderURL) } label: {
            SiteCard(site: site, dimmed: group.kind == .hidden, inList: inList)
        }
        .tileButton()
        .contextMenu {
            PinSourceButton(site: site, origin: config.origin)
            MovePinnedSourceButton(site: site, origin: config.origin)
            WatchNowRowButton(site: site, origin: config.origin)
            DiscoverSourceRowButton(site: site, origin: config.origin)
            HideSourceButton(site: site, origin: config.origin)
            SourceHistoryMenu(site: site, origin: config.origin)
            SourceAliasButton(site: site) { naming = $0 }
            SourceMediaKindMenu(site: site, origin: config.origin)
        }
        .accessibilityIdentifier("sources.match." + site.key)
    }
}
#endif

/// The Sources tab names itself in the sidebar; a page pushed to pick a source says what is being chosen.
private struct SitesTitle: ViewModifier {
    let picking: Bool
    var pickTitle: String? = nil
    /// A pushed page's own title (one subscription's sources, or all of them); nil for the tab's root.
    var title: String? = nil
    func body(content: Content) -> some View {
        if picking { content.screenTitle(pickTitle ?? L10n.text("Recommendation Source")) }
        else if let title { content.screenTitle(title) }
        else { content.tabTitle(L10n.text("Sources")) }
    }
}

#if !os(tvOS)
extension RecommendationSourceKind {
    var title: String {
        switch self {
        case .api: "TVBox API"
        case .catPaw: L10n.text("CatPaw")
        case .javascript: "JavaScript"
        case .python: "Python"
        case .jar: "JAR"
        case .cloudFiles: L10n.text("Drives & Servers")
        case .telegram: "Telegram"
        case .other: L10n.text("Other")
        }
    }
    /// For a menu: symbols the app's own line icons cover (`MenuIcon`).
    var symbol: String {
        switch self {
        case .api: "server.rack"
        case .catPaw: "sparkles"
        case .javascript: "doc.text"
        case .python: "list.bullet.rectangle"
        case .jar: "square.stack"
        case .cloudFiles: "internaldrive"
        case .telegram: "paperplane"
        case .other: "globe"
        }
    }
}
#endif

private extension Array where Element == SourceGroup {
    /// Only these sources, when given; groups left empty drop out.
    func limited(to keys: Set<String>?) -> [SourceGroup] {
        guard let keys else { return self }
        return compactMap { group in
            var kept = group
            kept.sites = group.sites.filter { keys.contains($0.key) }
            return kept.sites.isEmpty ? nil : kept
        }
    }

    /// Sites the query finds by name, pinyin or initials (`SourceNameMatch`, #4801); groups left empty drop out.
    func filtered(by query: String, groupText: [String: String] = [:]) -> [SourceGroup] { matching(query, groupText: groupText) }
}

extension Store {
    /// Each subscription's note by its address, for finding its sources by that tag (#6468).
    var subscriptionNotes: [String: String] {
        Dictionary(subscriptions.map { ($0.address, $0.note) }, uniquingKeysWith: { first, _ in first })
    }

    /// The switched-on subscription a source came from; nil for the built-in ones. A Telegram channel's source reads
    /// as built in but was added as a subscription of its own, so it names that one (#6652). A source two
    /// subscriptions share is the first one's, as on the Sources page.
    func subscriptionEntry(of site: Site) -> SubscriptionEntry? {
        if site.isTelegram { return SubscriptionFiling.entry(for: site, entries: subscriptions, documents: documents) }
        guard !site.isBuiltIn, let origin = site.provenance?.origin else { return nil }
        return subscriptions.first { $0.enabled && documents[$0.address]?.origin == origin }
    }

    /// The subscription a source is shown under: its group's, when the group came from one, so opening it (and
    /// removing it there) takes the subscription the viewer is looking at. A source two subscriptions share shows
    /// in both groups, and guessing by origin always took the first one — removing it from the second group's page
    /// then left the second subscription in Settings (#2230). Pinned and hidden groups fall back to the origin.
    func subscriptionEntry(of site: Site, in group: SourceGroup) -> SubscriptionEntry? {
        if case .subscription(let address) = group.kind,
           let entry = subscriptions.first(where: { $0.address == address }) {
            return entry
        }
        return subscriptionEntry(of: site)
    }

    /// How a source has been answering lately; see `SourceHealth`.
    func health(of site: Site) -> SourceHealth.Status {
        subscription.map { SourceHealth.shared.status(site, origin: $0.origin) } ?? .unknown
    }

    /// Whether `health(of:)` is `.failing`, for counts drawn on the Sources page: it reads only the cooldowns, so the
    /// page isn't drawn again for every answer a source gives during a search or a check (#7428).
    func isFailing(_ site: Site) -> Bool {
        subscription.map { SourceHealth.shared.failing(site, origin: $0.origin) } ?? false
    }
}

extension SourceHealth.Status {
    /// The dot that marks it; none until the source has been asked.
    var tint: Color? {
        switch self {
        case .unknown: nil
        case .healthy: .green
        case .unstable: Brand.amber
        case .failing: Brand.rose
        }
    }
    /// Only trouble: in search results every listed source has just answered.
    var warning: Color? { self == .unstable || self == .failing ? tint : nil }
    var summary: String {
        switch self {
        case .unknown: ""
        case .healthy: L10n.text("Responding normally")
        case .unstable: L10n.text("Slow or unreliable lately")
        case .failing: L10n.text("Failing; skipped in search for now")
        }
    }
}

#if os(iOS)
/// A group's sources as one grouped list on a phone: rows on one panel, with hairlines between them.
struct SiteList<Row: View>: View {
    let sites: [Site]
    @ViewBuilder let row: (Site) -> Row
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        LazyVStack(spacing: 0) {
            ForEach(Array(sites.enumerated()), id: \.element.id) { index, site in
                row(site)
                if index < sites.count - 1 {
                    // From under the name, as in the Settings app, not under the icon.
                    Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5).padding(.leading, 70)
                }
            }
        }
        .background { Color.clear.contentPanel(cornerRadius: 22) }
        .clipShape(shape)
    }
}
#endif

#if !os(tvOS)
/// Above a phone's list, or as one wide row above an iPad's or a Mac's grid: how many sources the group has and how
/// they answered lately, as one bar. Each count narrows the list to its sources (#3892), and Check All asks every source
/// at once instead of opening them one by one. It is the same check as Sources › Manage › Check Sources (#3626), which
/// lists what it found with a way to hide those.
struct SourceHealthSummary: View {
    @Environment(Store.self) private var store
    let sites: [Site]
    /// The folder total includes hidden and switched-off members. Only visible sites have health rows to filter.
    let totalCount: Int
    @Binding var filter: SourceHealth.Status?
    /// Above a grid of cards (iPad, Mac): the total, counts, the not-responding link and Check All on one line when
    /// they fit, with the bar under them; a narrow window gets the phone's stacked layout.
    var wide = false
    private static let kinds: [SourceHealth.Status] = [.healthy, .unstable, .failing, .unknown]
    var body: some View {
        let statuses = sites.map { store.health(of: $0) }
        let counts = Self.kinds.map { kind in (kind, statuses.filter { $0 == kind }.count) }.filter { $0.1 > 0 }
        // Nothing to show until a source has answered or failed: then the count alone.
        let checked = counts.contains(where: { $0.0 != .unknown })
        Group {
            if wide {
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 12) {
                            total
                            if checked { countRow(counts).padding(.leading, 8) }
                            Spacer(minLength: 8)
                            notResponding
                            checkButton
                        }
                        if checked { bar(counts) }
                    }
                    stacked(counts, checked: checked)
                }
            } else {
                stacked(counts, checked: checked)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Color.clear.contentPanel(cornerRadius: 22) }
        .accessibilityElement(children: .contain)
        // A filter whose last source moved on (a check made it healthy) shows everything again.
        .onChange(of: counts.map(\.0)) { _, kinds in if let filter, !kinds.contains(filter) { self.filter = nil } }
    }

    private var total: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(totalCount)").font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
            Text(L10n.text("Sources")).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    /// The phone's layout, and a narrow window's: the total, then the bar and the counts, and at the foot the
    /// not-responding link with Check All across from it, as the wide layout pairs them at the end of its row.
    private func stacked(_ counts: [(SourceHealth.Status, Int)], checked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if checked {
                total
                bar(counts)
                // Each count's capsule reaches past its text; the row moves out by as much, so the text lines up above.
                FlowLayout(spacing: 2) {
                    ForEach(counts, id: \.0) { kind, count in countButton(kind, count) }
                }
                .padding(.horizontal, -8)
                HStack(alignment: .center, spacing: 8) {
                    notResponding
                    Spacer(minLength: 8)
                    checkButton
                }
            } else {
                // Nothing checked yet: Check All beside the total, centred on it, instead of alone on a row of its own.
                HStack(alignment: .center, spacing: 8) {
                    total
                    Spacer(minLength: 8)
                    checkButton
                }
            }
        }
    }

    /// The counts on one line, for the wide layout.
    private func countRow(_ counts: [(SourceHealth.Status, Int)]) -> some View {
        HStack(spacing: 2) {
            ForEach(counts, id: \.0) { kind, count in countButton(kind, count) }
        }
        .padding(.horizontal, -8)
        .fixedSize()
    }

    private func bar(_ counts: [(SourceHealth.Status, Int)]) -> some View {
        GeometryReader { proxy in
            let gaps = CGFloat(max(counts.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(counts, id: \.0) { kind, count in
                    Rectangle().fill(Self.color(kind))
                        .frame(width: max(4, (proxy.size.width - gaps) * CGFloat(count) / CGFloat(max(sites.count, 1))))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.08))
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    /// A status and its count; tapped, the list below shows only those sources, and tapped again, all of them.
    private func countButton(_ kind: SourceHealth.Status, _ count: Int) -> some View {
        let chosen = filter == kind
        return Button {
            withAnimation(.snappy(duration: 0.25)) { filter = chosen ? nil : kind }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(Self.color(kind)).frame(width: 8, height: 8)
                Text(Self.title(kind)).foregroundStyle(chosen ? .primary : .secondary)
                Text("\(count)").monospacedDigit().foregroundStyle(.primary)
            }
            .font(.footnote.weight(chosen ? .semibold : .regular))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(chosen ? 0.14 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("sources.health." + Self.id(kind))
    }

    /// Check All, or while checking how far it got; tapped then, it stops.
    @ViewBuilder private var checkButton: some View {
        let check = store.sourceCheck
        // One check runs for the whole app. Its progress shows on the pages whose sources it asks; another subscription's
        // page showed it too, counting that page's sources (#4400), and offers Check All for its own instead.
        let asked = Set(check.round.map(\.id))
        if check.running, sites.contains(where: { asked.contains($0.id) }) {
            Button { check.stop() } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("Checking %@ of %@", String(check.done), String(check.total))).monospacedDigit()
                }
                .font(.footnote.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityHint(L10n.text("Stop"))
            .accessibilityIdentifier("sources.checkAll")
        } else {
            Button { store.checkSources(sites) } label: {
                Label(L10n.text("Check All"), systemImage: "stethoscope").font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .disabled(sites.isEmpty)
            .accessibilityIdentifier("sources.checkAll")
        }
    }

    /// After a check: how many of these sources didn't answer, opening the list where they can be hidden.
    @ViewBuilder private var notResponding: some View {
        let check = store.sourceCheck
        let count = check.running ? 0 : sites.filter { check.outcome($0)?.isFailure == true }.count
        if count > 0 {
            RouteLink { SourceCheckView() } label: {
                HStack(spacing: 6) {
                    Label(L10n.text("%lld not responding", count), systemImage: "eye.slash")
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .font(.footnote.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityIdentifier("sources.checkResults")
        }
    }

    private static func color(_ kind: SourceHealth.Status) -> Color { kind.tint ?? Color.secondary.opacity(0.45) }
    private static func title(_ kind: SourceHealth.Status) -> String {
        switch kind {
        case .healthy: L10n.text("Working")
        case .unstable: L10n.text("Slow")
        case .failing: L10n.text("Failing")
        case .unknown: L10n.text("Not Checked")
        }
    }
    private static func id(_ kind: SourceHealth.Status) -> String {
        switch kind {
        case .healthy: "healthy"
        case .unstable: "slow"
        case .failing: "failing"
        case .unknown: "unknown"
        }
    }
}

#endif

/// A source's health as a dot beside its name.
struct SourceHealthDot: View {
    let status: SourceHealth.Status
    #if os(tvOS)
    private let size: CGFloat = 14
    #else
    private let size: CGFloat = 8
    #endif
    var body: some View {
        if let tint = status.tint {
            Image(systemName: "circle.fill").font(.system(size: size)).foregroundStyle(tint).accessibilityLabel(status.summary)
        }
    }
}

/// A source as an app-icon tile plus its name: the name's emoji becomes the icon, its taglines
/// ("不卡", "秒播") and engine a quiet second line, so a page of sources reads like a launcher
/// rather than a wall of identical badges. Use with `tileButton()`: on tvOS the card lights up itself.
struct SiteCard: View {
    @Environment(Store.self) private var store
    @Environment(\.isFocused) private var isFocused
    let site: Site
    /// A source the viewer hid, shown only while hidden sources are revealed.
    var dimmed = false
    /// The pin badge on the icon; off in Watch Now's Pinned Sources, where every card is pinned.
    var marksPinned = true
    /// "Recommended" under a built-in source; off under a heading that already says it.
    var namesEngine = true
    /// Whether this is the source currently chosen, when picking one (`SitesView.pick`); nil when not picking.
    var chosen: Bool? = nil
    /// A row of a phone's grouped list (`SiteList`): smaller, without a card of its own.
    var inList = false
    /// A card half a phone wide, in Two Columns (#5792): a smaller icon and no chevron, so the name has room.
    var compact = false
    /// Whether the card is chosen while the page is selecting (#6827); nil when it isn't. Selecting, a source left out of
    /// search says so, since that is what the page's actions change.
    var selection: Bool? = nil
    /// The subscription's name when another source in the same list shares this source's name (#11475).
    var subscriptionLabel: String? = nil
    #if os(tvOS)
    private var focused: Bool { isFocused }
    private let icon: CGFloat = 88, padding: CGFloat = 20, radius: CGFloat = 28
    #else
    private var icon: CGFloat { inList ? 42 : compact ? 36 : 48 }
    private var padding: CGFloat { compact ? 10 : 12 }
    private let radius: CGFloat = 16
    // Keyboard focus on the Mac must not turn the text black on a dark panel.
    private let focused = false
    #endif
    var body: some View {
        let label = SourceLabel(site.name)
        let pinned = marksPinned && (store.subscription.map { store.pinnedSources.contains(site, origin: $0.origin) } ?? false)
        let runs = site.isBuiltIn || site.canBrowse(jarURL: store.subscription?.spiderURL)
        // The viewer's note on it, else the subscription's name for a source they renamed (#7202), before its taglines.
        let own = [site.note ?? site.ownName, subscriptionLabel].compactMap { $0 }
        let detail = runs ? (own + label.parts.dropFirst() + [engine].compactMap { $0 }).joined(separator: " · ") : site.compatibility
        HStack(spacing: padding) {
            #if !os(tvOS)
            if let selection { SelectionMark(selected: selection, size: compact ? 20 : 24) }
            #endif
            SourceIcon(site: site, label: label, size: icon)
                .opacity(runs ? 1 : 0.45)
                // A badge on the icon, not another line, so pinned cards keep the grid's height.
                .overlay(alignment: .bottomTrailing) {
                    if pinned {
                        Image(systemName: "pin.fill").font(.system(size: icon * 0.18, weight: .bold)).foregroundStyle(Brand.onAccent)
                            .frame(width: icon * 0.36, height: icon * 0.36).background(Brand.accent, in: Circle())
                            .overlay { Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1) }
                            .offset(x: icon * 0.1, y: icon * 0.1)
                            .accessibilityLabel(L10n.text("Pinned"))
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(label.parts[0]).font(.headline).lineLimit(1)
                        .foregroundStyle(focused ? Color.black : runs ? Color.primary : Color.secondary)
                    if runs { SourceHealthDot(status: store.health(of: site)) }
                    if let origin = store.subscription?.origin, Incognito.shared.coversSource(origin: site.origin(or: origin), sourceKey: site.sourceKey) {
                        UnsavedHistoryMark(color: focused ? Color.black.opacity(0.6) : Color.secondary)
                    }
                    if dimmed { Text(L10n.text("Hidden")).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    else if selection != nil, let origin = store.subscription?.origin, !store.searchSources.includes(site, origin: origin) {
                        Text(L10n.text("Not Searched")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).lineLimit(1)
                        .foregroundStyle(focused ? Color.black.opacity(0.6) : runs ? Color.secondary : Brand.amber)
                }
            }
            Spacer(minLength: 0)
            if chosen == true {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(focused ? Color.black : Brand.accent)
                    .accessibilityHidden(true)
            }
            #if !os(tvOS)
            if chosen == nil, selection == nil, !compact { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            #endif
        }
        .padding(.horizontal, inList ? 16 : padding).padding(.vertical, inList ? 11 : padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if !inList { TileSurface(focused: focused, radius: radius) } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .opacity(dimmed ? 0.45 : 1)
        .growsIntoPage(cornerRadius: radius)
    }

    /// Which engine runs a source is an implementation detail; only built-in sources say so. A drive or media server
    /// from Cloud Files is built in too, but it is the viewer's own, not a source Yingxia recommends (#3597).
    private var engine: String? { namesEngine && site.isBuiltIn && !site.isCloudFiles ? L10n.text("Recommended") : nil }
}

/// A launcher tile's own surface (source cards, live playlists).
struct TileSurface: View {
    var focused: Bool
    var radius: CGFloat
    #if os(macOS)
    @Environment(\.cardFlies) private var flies
    #endif
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if os(tvOS)
        // Like the system's focused buttons: a quiet tile at rest, a bright plate under focus.
        shape.fill(focused ? Color.white : Color.white.opacity(0.07))
            .overlay { shape.strokeBorder(.white.opacity(focused ? 0 : 0.06), lineWidth: 1) }
        #elseif os(macOS)
        if flies { Color.clear } else { Color.clear.contentPanel(cornerRadius: radius) }
        #else
        Color.clear.contentPanel(cornerRadius: radius)
        #endif
    }
}

/// A source's icon: Bilibili's own mark, otherwise a `MonogramIcon`.
struct SourceIcon: View {
    let site: Site
    let label: SourceLabel
    var size: CGFloat
    var body: some View {
        if site.isBilibili { BilibiliMark(size: size) } else {
            MonogramIcon(seed: site.name, label: label, size: size, systemImage: site.symbol)
        }
    }
}

/// The emoji a name starts with (or its first character, or a symbol) on a tile whose colour is
/// derived from the name, so neighbours differ.
struct MonogramIcon: View {
    let seed: String
    let label: SourceLabel
    var size: CGFloat
    var systemImage: String?
    private static let tints: [Color] = [
        Brand.indigo, Brand.amber, Brand.rose,
        Color(red: 0.30, green: 0.66, blue: 0.60), Color(red: 0.42, green: 0.56, blue: 0.92),
        Color(red: 0.62, green: 0.48, blue: 0.88), Color(red: 0.52, green: 0.72, blue: 0.38),
    ]
    /// The tile's colour for `seed`, for cards that match it.
    static func tint(for seed: String) -> Color {
        // A stable hash: `hashValue` changes every launch.
        tints[seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % tints.count]
    }
    var body: some View {
        let tint = Self.tint(for: seed)
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Group {
            if let systemImage {
                // Sized by frame rather than font: font-sized symbols sit off-center (baseline/ascent padding) before macOS 26.
                Image(systemName: systemImage).resizable().scaledToFit().fontWeight(.semibold)
                    .frame(width: size * 0.46, height: size * 0.46).foregroundStyle(.white)
            } else if let symbol = label.symbol {
                Text(symbol).font(.system(size: size * 0.5))
            } else {
                Text(String(label.parts[0].prefix(1)).uppercased()).font(.system(size: size * 0.44, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size, alignment: .center)
        .background(LinearGradient(colors: [tint, tint.opacity(0.62)], startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
        // A soft gloss on the top half, as on an app icon.
        .overlay { shape.fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)], startPoint: .top, endPoint: .center)) }
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
        .accessibilityHidden(true)
    }
}

struct PinSourceButton: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL
    var body: some View {
        let pinned = store.pinnedSources.contains(site, origin: origin)
        Button { store.pinnedSources.toggle(site, origin: origin) } label: {
            Label(L10n.text(pinned ? "Unpin source" : "Pin source"), systemImage: pinned ? "pin.slash" : "pin")
        }.accessibilityIdentifier("source.pin." + site.key)
    }
}

struct MovePinnedSourceButton: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL
    var body: some View {
        if store.pinnedSources.contains(site, origin: origin) {
            Button { store.pinnedSources.move(site, origin: origin, by: -1) } label: {
                Label(L10n.text("Move Up"), menuIcon: "arrow.up")
            }
            Button { store.pinnedSources.move(site, origin: origin, by: 1) } label: {
                Label(L10n.text("Move Down"), menuIcon: "arrow.down")
            }
            Button { store.pinnedSources.move(site, origin: origin, by: -Int.max) } label: {
                Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line")
            }
            Button { store.pinnedSources.move(site, origin: origin, by: Int.max) } label: {
                Label(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line")
            }
        }
    }
}

struct HideSourceButton: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL
    /// Told once this button hid the source.
    var onHide: (() -> Void)?
    var body: some View {
        let hidden = store.hiddenSources.contains(site, origin: origin)
        Button {
            store.hiddenSources.toggle(site, origin: origin)
            if !hidden { onHide?() }
        } label: {
            Label(L10n.text(hidden ? "Unhide Source" : "Hide Source"), systemImage: hidden ? "eye" : "eye.slash")
        }.accessibilityIdentifier("source.hide." + site.key)
    }
}

/// In a Telegram source's menu or bar: fold the channel's promo and scam posts out of its pages.
/// The heuristic and the per-source choice live in `TelegramPromoFilter`; the next page the source
/// loads reads filtered.
struct TelegramPromosButton: View {
    let site: Site
    /// Kept here as well as in defaults, which SwiftUI doesn't watch: the page bar's button would otherwise keep its old title.
    @State private var on: Bool
    init(site: Site) { self.site = site; _on = State(initialValue: TelegramPromoFilter.hidesPromos(site)) }
    var body: some View {
        Button { on.toggle(); TelegramPromoFilter.setHidesPromos(site, on) } label: {
            Label(L10n.text(on ? "Show Promo Posts" : "Hide Promo Posts"), systemImage: on ? "eye" : "eye.slash")
        }.accessibilityIdentifier("source.promos." + site.key)
    }
}

/// Context-menu moves within the viewer's own source order.
struct MoveSourceButtons: View {
    @Environment(Store.self) private var store
    let site: Site
    let sites: [Site]
    var body: some View {
        if let index = sites.firstIndex(where: { $0.id == site.id }) {
            if index > 0 {
                Button { store.moveSource(site, to: 0) } label: { Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") }
            }
            if index < sites.count - 1 {
                Button { store.moveSource(site, to: sites.count) } label: { Label(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") }
            }
        }
    }
}

/// The Sources page's header: the switch for the viewer's own order (`SourceOrder`), the top of
/// that order at a glance, and the way into arranging it.
struct SourceOrderCard: View {
    @Environment(Store.self) private var store
    let sites: [Site]
    let arrange: () -> Void
    private var enabled: Binding<Bool> {
        Binding { store.sourceOrder.enabled } set: { on in withAnimation(.smooth) { store.setCustomSourceOrder(on) } }
    }
    private var detail: String {
        L10n.text(store.sourceOrder.enabled ? "Sources at the top are searched first, and their results are listed first. Watch Now lists sources in this order too."
                                            : "Yingxia searches quick, reliable sources first.")
    }
    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 8) {
            TVSettingsToggle(title: L10n.text("Custom Search Order"), detail: detail, isOn: enabled)
                .accessibilityIdentifier("sources.order.toggle")
            if !store.sourceOrder.enabled {
                TVSettingsToggle(title: L10n.text("Recently Watched First"), detail: L10n.text("In each group, the sources you watched last come first, going by Playback History."),
                                 isOn: Binding { store.sourceOrder.recentFirst } set: { store.sourceOrder.recentFirst = $0 })
                    .accessibilityIdentifier("sources.order.recent")
            }
            if store.sourceOrder.enabled {
                Button(action: arrange) {
                    TVSettingsRowLabel(title: L10n.text("Arrange Sources"), chevron: true) { SourceOrderPreview(sites: sites) }
                }
                .glassRow()
                .accessibilityIdentifier("sources.order.arrange")
            }
        }
        #else
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconTile(symbol: "arrow.up.arrow.down", tint: Brand.indigo, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("Custom Search Order")).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle(L10n.text("Custom Search Order"), isOn: enabled).labelsHidden().toggleStyle(.switch).settingsSwitch()
                    .settingsSwitch()
                    .accessibilityIdentifier("sources.order.toggle")
            }
            if store.sourceOrder.enabled {
                Divider()
                HStack(spacing: 12) {
                    // As many icons as fit beside the button.
                    ViewThatFits(in: .horizontal) {
                        SourceOrderPreview(sites: sites, limit: 5)
                        SourceOrderPreview(sites: sites, limit: 4)
                        SourceOrderPreview(sites: sites, limit: 3)
                    }
                    Spacer(minLength: 8)
                    Button(action: arrange) {
                        Label(L10n.text("Arrange"), systemImage: "arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Brand.onAccent)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .background(Brand.accent, in: Capsule())
                    }
                    .buttonStyle(LiftButtonStyle())
                    .accessibilityIdentifier("sources.order.arrange")
                }
            }
        }
        .padding(16)
        .contentPanel(cornerRadius: 22)
        #endif
    }
}

/// The first sources of an order, as numbered icons.
struct SourceOrderPreview: View {
    let sites: [Site]
    var limit = 5
    #if os(tvOS)
    private let size: CGFloat = 44
    #else
    private let size: CGFloat = 30
    #endif
    var body: some View {
        let shown = Array(sites.prefix(limit))
        HStack(spacing: size * 0.32) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, site in
                SourceIcon(site: site, label: SourceLabel(site.name), size: size)
                    .overlay(alignment: .topLeading) {
                        SourceRankBadge(rank: index + 1, size: size * 0.52).offset(x: -size * 0.18, y: -size * 0.18)
                    }
            }
            if sites.count > shown.count {
                Text(verbatim: "+\(sites.count - shown.count)").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        // Room for the badges that stick out.
        .padding(.top, size * 0.18).padding(.leading, size * 0.18)
        .accessibilityHidden(true)
    }
}

struct SourceRankBadge: View {
    let rank: Int
    var size: CGFloat
    var body: some View {
        Text(rank, format: .number).font(.system(size: size * 0.62, weight: .bold, design: .rounded)).monospacedDigit()
            .foregroundStyle(Brand.onAccent)
            .padding(.horizontal, size * 0.2)
            .frame(minWidth: size, minHeight: size)
            .background(Brand.accent, in: Capsule())
            .overlay { Capsule().strokeBorder(.black.opacity(0.25), lineWidth: 1) }
    }
}

/// One source in the order editor: its place, icon, name and health.
private struct SourceOrderRow: View {
    @Environment(Store.self) private var store
    let site: Site
    let rank: Int
    #if os(tvOS)
    private let icon: CGFloat = 56, rankWidth: CGFloat = 44
    private let title = Font.system(size: 29, weight: .medium), caption = Font.system(size: 22)
    #else
    private let icon: CGFloat = 32, rankWidth: CGFloat = 26
    private let title = Font.body.weight(.medium), caption = Font.caption
    #endif
    var body: some View {
        let label = SourceLabel(site.name)
        let detail = (label.parts.dropFirst() + [site.isBuiltIn && !site.isCloudFiles ? L10n.text("Recommended") : nil].compactMap { $0 }).joined(separator: " · ")
        // A source left out of the search scope still has its place — Watch Now orders by this list too — so it stays
        // in the editor, dimmed, with a mark saying search skips it (#11941).
        let excluded = store.searchSources.isLimited
            && (store.subscription.map { !store.searchSources.includes(site, origin: $0.origin) } ?? false)
        HStack(spacing: 12) {
            Text(rank, format: .number).font(caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(rank <= 3 ? Color.primary : Color.secondary)
                .frame(minWidth: rankWidth, alignment: .trailing)
            SourceIcon(site: site, label: label, size: icon)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(label.parts[0]).font(title).lineLimit(1)
                    SourceHealthDot(status: store.health(of: site))
                    if excluded {
                        Text(L10n.text("Not searched"))
                            .font(caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                if !detail.isEmpty { Text(detail).font(caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            #if os(macOS)
            // macOS lists draw no handle of their own; any part of the row drags.
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            #endif
        }
        .padding(.vertical, 3)
        .opacity(excluded ? 0.55 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityHint(excluded ? Text(L10n.text("Not searched")) : Text(verbatim: ""))
    }
}

/// The viewer's source order as a list to drag into place. tvOS has no dragging: there, choose a
/// source, then where it goes; each move is saved at once.
struct SourceOrderEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var sites: [Site]
    /// What Reset goes back to.
    private let automatic: [Site]
    #if os(tvOS)
    @State private var moving: Site?
    #endif

    init(sites: [Site], automatic: [Site]) {
        _sites = State(initialValue: sites)
        self.automatic = automatic
    }

    private var isAutomatic: Bool { sites.map(\.id) == automatic.map(\.id) }

    /// The quickest sources first, by the times searches and checks already measured; it asks no source (#6368).
    private func sortByResponseTime() {
        guard let origin = store.subscription?.origin else { return }
        let seconds = sites.map { SourceHealth.shared.responseSeconds($0, origin: origin) }
        withAnimation(.smooth) { sites = SourceHealth.quickestFirst(sites, seconds: seconds) }
    }

    /// Searched sources first, the dimmed rest after; each keeps its relative place (#11941). The move is the user's:
    /// it saves into the order Watch Now follows too.
    private func moveSearchedToTop() {
        guard let origin = store.subscription?.origin, store.searchSources.isLimited else { return }
        let grouped = sites.filter { store.searchSources.includes($0, origin: origin) }
            + sites.filter { !store.searchSources.includes($0, origin: origin) }
        withAnimation(.smooth) { sites = grouped }
        save()
    }

    private func save() {
        if let config = store.subscription { store.sourceOrder.save(sites, origin: config.origin) }
    }

    #if !os(tvOS)
    private var enabled: Binding<Bool> {
        Binding { store.sourceOrder.enabled } set: { on in withAnimation(.smooth) { store.setCustomSourceOrder(on) } }
    }
    #endif

    var body: some View {
        #if os(tvOS)
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Choose a source to move it. Sources at the top are searched first, and their results are listed first. Watch Now lists sources in this order too."))
                        .font(.system(size: 24)).foregroundStyle(.secondary).padding(.bottom, 12)
                    if store.searchSources.isLimited {
                        Text(L10n.text("Dimmed sources are left out of search, but Watch Now still follows this order. Adjust the scope under Sources to Search."))
                            .font(.system(size: 20)).foregroundStyle(.secondary).padding(.bottom, 12)
                    }
                    ForEach(Array(sites.enumerated()), id: \.element.id) { index, site in
                        Button { moving = site } label: { SourceOrderRow(site: site, rank: index + 1).frame(maxWidth: .infinity) }
                            .glassRow()
                            .accessibilityIdentifier("sources.order.row." + site.key)
                    }
                    TVSettingsAction(title: L10n.text("Sort by Response Time")) { sortByResponseTime(); save() }
                        .accessibilityIdentifier("sources.order.speed")
                        .padding(.top, 16)
                    if store.searchSources.isLimited {
                        TVSettingsAction(title: L10n.text("Move Searched to Top")) { moveSearchedToTop() }
                            .accessibilityIdentifier("sources.order.searchedFirst")
                    }
                    TVSettingsAction(title: L10n.text("Reset"), destructive: true) {
                        withAnimation(.smooth) { sites = automatic }
                        save()
                    }
                    .disabled(isAutomatic)
                }
                .glassRowInsets()
            }
            .screenTitle(L10n.text("Arrange Sources"))
            .screenBackdrop()
            .confirmationDialog(moving.map { SourceLabel($0.name).parts[0] } ?? "",
                                isPresented: Binding { moving != nil } set: { if !$0 { moving = nil } },
                                titleVisibility: .visible, presenting: moving) { site in
                let index = sites.firstIndex { $0.id == site.id } ?? 0
                if index > 0 {
                    Button(L10n.text("Move to Top")) { move(site, to: 0) }
                    Button(L10n.text("Move Up")) { move(site, to: index - 1) }
                }
                if index < sites.count - 1 {
                    Button(L10n.text("Move Down")) { move(site, to: index + 2) }
                    Button(L10n.text("Move to Bottom")) { move(site, to: sites.count) }
                }
            }
        }
        .frame(width: 1100, height: 800)
        .onExitCommand { dismiss() }
        #else
        NavigationStack {
            List {
                // The switch the page's card had, before it moved under Edit (#973, #994).
                Section {
                    Toggle(isOn: enabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.text("Custom Search Order"))
                            if !store.sourceOrder.enabled {
                                Text(L10n.text("Yingxia searches quick, reliable sources first.")).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("sources.order.toggle")
                    #if os(iOS)
                    .listRowBackground(Surface.color)
                    // The first row is always there to find the list from (#3033).
                    .background { ReorderAutoscroll() }
                    #endif
                    if store.sourceOrder.enabled {
                        Button(L10n.text("Sort by Response Time"), action: sortByResponseTime)
                            #if os(iOS)
                            .listRowBackground(Surface.color)
                            #endif
                            .accessibilityIdentifier("sources.order.speed")
                        if store.searchSources.isLimited {
                            Button(L10n.text("Move Searched to Top"), action: moveSearchedToTop)
                                #if os(iOS)
                                .listRowBackground(Surface.color)
                                #endif
                                .accessibilityIdentifier("sources.order.searchedFirst")
                        }
                    } else {
                        Toggle(isOn: Binding { store.sourceOrder.recentFirst } set: { store.sourceOrder.recentFirst = $0 }) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.text("Recently Watched First"))
                                Text(L10n.text("In each group, the sources you watched last come first, going by Playback History.")).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .settingsSwitch()
                        .accessibilityIdentifier("sources.order.recent")
                        #if os(iOS)
                        .listRowBackground(Surface.color)
                        #endif
                    }
                }
                if store.sourceOrder.enabled {
                    Section {
                        ForEach(Array(sites.enumerated()), id: \.element.id) { index, site in
                            SourceOrderRow(site: site, rank: index + 1)
                                #if os(iOS)
                                .listRowBackground(Surface.color)
                                #endif
                                .accessibilityIdentifier("sources.order.row." + site.key)
                                // One-tap moves, as tvOS has in its dialog: dragging a long list one row at a
                                // time is slow when a source belongs at the very top (#2912).
                                .contextMenu {
                                    if index > 0 {
                                        Button(L10n.text("Move to Top")) { move(site, to: 0) }
                                        Button(L10n.text("Move Up")) { move(site, to: index - 1) }
                                    }
                                    if index < sites.count - 1 {
                                        Button(L10n.text("Move Down")) { move(site, to: index + 2) }
                                        Button(L10n.text("Move to Bottom")) { move(site, to: sites.count) }
                                    }
                                }
                        }
                        .onMove { sites.move(fromOffsets: $0, toOffset: $1) }
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Drag sources to reorder them. Sources at the top are searched first, and their results are listed first. Watch Now lists sources in this order too."))
                            if store.searchSources.isLimited {
                                Text(L10n.text("Dimmed sources are left out of search, but Watch Now still follows this order. Adjust the scope under Sources to Search."))
                            }
                        }
                    }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle(L10n.text("Arrange Sources"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { if store.sourceOrder.enabled { save() }; dismiss() }.fontWeight(.semibold)
                        .accessibilityIdentifier("sources.order.done")
                }
                #if os(iOS)
                ToolbarItem(placement: .bottomBar) {
                    Button(L10n.text("Reset")) { withAnimation(.smooth) { sites = automatic } }.disabled(isAutomatic || !store.sourceOrder.enabled)
                }
                #else
                ToolbarItem(placement: .destructiveAction) {
                    Button(L10n.text("Reset")) { withAnimation(.smooth) { sites = automatic } }.disabled(isAutomatic || !store.sourceOrder.enabled)
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 600)
        #endif
        #endif
    }

    /// Move one source to an offset, reusing the tvOS dialog's logic. tvOS saves each move at once; elsewhere
    /// the editor saves on Done, so Cancel can still drop the moves (#2912).
    private func move(_ site: Site, to offset: Int) {
        guard let index = sites.firstIndex(where: { $0.id == site.id }) else { return }
        withAnimation(.smooth) { sites.move(fromOffsets: [index], toOffset: offset) }
        #if os(tvOS)
        save()
        #endif
    }
}

/// Opens `HiddenSourcesEditor`, under the search order on the sources page.
struct HideSourcesCard: View {
    let hidden: Int
    /// One line, under a list that is about something else (a picker).
    var slim = false
    let open: () -> Void
    private var value: String { hidden > 0 ? L10n.text("%lld hidden", hidden) : "" }
    var body: some View {
        #if os(tvOS)
        Button(action: open) { TVSettingsRowLabel(title: L10n.text("Hide or Show Sources"), value: value, chevron: true) }
            .glassRow()
            .accessibilityIdentifier("sources.hidden.open")
        #else
        Button(action: open) {
            HStack(spacing: 14) {
                IconTile(symbol: "eye.slash", tint: Brand.teal, size: slim ? 32 : 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("Hide or Show Sources")).font(slim ? .body : .headline).foregroundStyle(.primary).lineLimit(slim ? 1 : nil)
                    if !slim {
                        Text(L10n.text("Choose many sources at once, or a whole subscription.")).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if !value.isEmpty { Text(value).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, slim ? 11 : 16)
            .contentPanel(cornerRadius: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sources.hidden.open")
        #endif
    }
}

/// Hiding or showing many sources at once: a ticked source is shown; Show All and Hide All take a whole group.
/// Sources stay in their own group here, hidden or not, and each change is saved at once.
struct HiddenSourcesEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Groups opened by the user, by group id (#2282, #7717): when more than one group exists, groups start folded
    /// so long subscription lists don't require endless scrolling.
    @State private var expanded = Set<String>()
    /// The hidden sources' own list, at the top (#6603), folded away: it is long for whoever hides many and picks them
    /// group by group (#9659). It starts folded, as the groups do, with its count in the heading (#9521: two hundred
    /// hidden sources to scroll past before the first group). Opened or folded, it stays that way the next time.
    @StoredSetting("sources.hiddenListFolded") private var foldsHiddenList = true
    /// Hide All Sources asks first (#6015): hiding a hundred sources in one tap is easy to reach for when the ones to
    /// keep were the next taps.
    @State private var confirmsHideAll = false

    private func isHidden(_ site: Site) -> Bool {
        store.subscription.map { store.hiddenSources.contains(site, origin: $0.origin) } ?? false
    }
    private func setHidden(_ sites: [Site], _ hidden: Bool) {
        guard let config = store.subscription else { return }
        store.hiddenSources.setHidden(sites, origin: config.origin, hidden: hidden)
    }

    /// Shown sources whose last answers, at least two in a row, were failures (`SourceHealth`): the dead ones a
    /// subscription still lists. A subscription's sources can't be deleted one by one, only hidden (#669).
    private func notWorking(_ groups: [SourceGroup]) -> [Site] {
        guard let config = store.subscription else { return [] }
        var seen = Set<Site.ID>()
        return groups.flatMap(\.sites).filter { site in
            seen.insert(site.id).inserted && !isHidden(site) && SourceHealth.shared.failedRepeatedly(site, origin: config.origin)
        }
    }

    /// How many sources are shown: all of them but the hidden ones, each counted once however many groups list it.
    private func shownCount(_ groups: [SourceGroup]) -> Int {
        var seen = Set<Site.ID>()
        return groups.flatMap(\.sites).filter { seen.insert($0.id).inserted && !isHidden($0) }.count
    }

    /// Every hidden source on its own, before the groups (#6603): the page's groups hold shown and hidden sources
    /// together, so a subscription of a hundred sources buried the few that were hidden and finding one meant
    /// folding groups and reading down each.
    private func hiddenOnly(_ groups: [SourceGroup]) -> [Site] {
        var seen = Set<Site.ID>()
        return groups.flatMap(\.sites).filter { isHidden($0) && seen.insert($0.id).inserted }
    }

    var body: some View {
        let groups = store.sourceGroups(includeHidden: true)
        let hiddenCount = hiddenOnly(groups).count
        let shownTotal = shownCount(groups)
        let failing = notWorking(groups)
        let hiddenSites = hiddenOnly(groups)
        #if os(tvOS)
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Ticked sources are shown. Hidden sources stay out of Watch Now and search."))
                        .font(.system(size: 24)).foregroundStyle(.secondary).padding(.bottom, 12)
                    HStack(spacing: 16) {
                        if hiddenCount > 0 {
                            TVSettingsAction(title: L10n.text("Show All Sources")) { setHidden(groups.flatMap(\.sites), false) }
                        }
                        TVSettingsAction(title: L10n.text("Hide All Sources")) { confirmsHideAll = true }
                            .disabled(shownTotal == 0)
                    }
                    .focusSection()
                    .padding(.bottom, failing.isEmpty ? 16 : 0)
                    if !failing.isEmpty {
                        TVSettingsAction(title: L10n.text("Hide Sources That Aren't Working (%lld)", failing.count)) { setHidden(failing, true) }
                            .padding(.bottom, 16)
                    }
                    if !hiddenSites.isEmpty {
                        Text(L10n.text("%lld hidden", hiddenSites.count)).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                            .padding(.top, 20).padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(hiddenSites) { site in
                            let label = SourceLabel(site.name)
                            Button { setHidden([site], false) } label: {
                                TVSettingsRowLabel(title: label.parts[0], detail: label.parts.count > 1 ? label.parts.dropFirst().joined(separator: " · ") : nil, value: L10n.text("Hidden")) {
                                    Image(systemName: "circle").font(.system(size: 30))
                                }
                            }
                            .glassRow()
                            .accessibilityIdentifier("sources.hidden.onlyRow." + site.key)
                        }
                    }
                    ForEach(groups) { group in
                        let hidden = group.sites.filter(isHidden)
                        Text(L10n.text(group.title)).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                            .padding(.top, 20).padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                        HStack(spacing: 16) {
                            TVSettingsAction(title: L10n.text("Show All")) { setHidden(group.sites, false) }.disabled(hidden.isEmpty)
                            TVSettingsAction(title: L10n.text("Hide All")) { setHidden(group.sites, true) }.disabled(hidden.count == group.sites.count)
                        }
                        .focusSection()
                        ForEach(group.sites) { site in
                            let shown = !isHidden(site)
                            let label = SourceLabel(site.name)
                            Button { setHidden([site], shown) } label: {
                                TVSettingsRowLabel(title: label.parts[0], detail: label.parts.count > 1 ? label.parts.dropFirst().joined(separator: " · ") : nil, value: shown ? nil : L10n.text("Hidden")) {
                                    Image(systemName: shown ? "checkmark.circle.fill" : "circle").font(.system(size: 30))
                                }
                            }
                            .glassRow()
                            .accessibilityAddTraits(shown ? [.isSelected] : [])
                            .accessibilityIdentifier("sources.hidden.row." + site.key)
                        }
                    }
                }
                .glassRowInsets()
            }
            .screenTitle(L10n.text("Hide or Show Sources"))
            .screenBackdrop()
        }
        .frame(width: 1100, height: 800)
        .onExitCommand { dismiss() }
        .confirmationDialog(L10n.text("Hide all %lld sources?", shownTotal), isPresented: $confirmsHideAll, titleVisibility: .visible) {
            Button(L10n.text("Hide All Sources"), role: .destructive) { setHidden(groups.flatMap(\.sites), true) }
        }
        #else
        NavigationStack {
            List {
                Section {
                    Text(L10n.text("Ticked sources are shown. Hidden sources stay out of Watch Now and search."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        #if os(iOS)
                        .listRowBackground(Surface())
                        #endif
                    if !failing.isEmpty {
                        Button { withAnimation(.smooth) { setHidden(failing, true) } } label: {
                            Label(L10n.text("Hide Sources That Aren't Working (%lld)", failing.count), systemImage: "eye.slash")
                        }
                        .accessibilityIdentifier("sources.hidden.failing")
                        #if os(iOS)
                        .listRowBackground(Surface())
                        #endif
                    }
                } footer: {
                    Text(L10n.text("Sources come from your subscriptions, so a source is hidden rather than deleted. To delete a whole subscription, open it in Settings."))
                }
                if !hiddenSites.isEmpty {
                    Section {
                        if !foldsHiddenList {
                            ForEach(hiddenSites) { site in
                                Button { setHidden([site], false) } label: { HiddenSourceRow(site: site, shown: false) }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("sources.hidden.onlyRow." + site.key)
                                    #if os(iOS)
                                    .listRowBackground(Surface())
                                    #endif
                            }
                        }
                    } header: {
                        Button { withAnimation(.smooth) { foldsHiddenList.toggle() } } label: {
                            HStack(spacing: 4) {
                                Image(systemName: foldsHiddenList ? "chevron.right" : "chevron.down")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(L10n.text("%lld hidden", hiddenSites.count))
                            }
                        }
                        .buttonStyle(.borderless)
                        .textCase(nil)
                        .accessibilityIdentifier("sources.hidden.onlyFold")
                    }
                }
                ForEach(groups) { group in
                    let hidden = group.sites.filter(isHidden)
                    let folded = groups.count > 1 && !expanded.contains(group.id)
                    Section {
                        if !folded {
                            ForEach(group.sites) { site in
                                let shown = !isHidden(site)
                                Button { setHidden([site], shown) } label: { HiddenSourceRow(site: site, shown: shown) }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(shown ? [.isSelected] : [])
                                    .accessibilityIdentifier("sources.hidden.row." + site.key)
                                    #if os(iOS)
                                    .listRowBackground(Surface())
                                    #endif
                            }
                        }
                    } header: {
                        HStack(spacing: 12) {
                            if groups.count > 1 {
                                Button {
                                    withAnimation(.smooth) {
                                        if folded { expanded.insert(group.id) } else { expanded.remove(group.id) }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: folded ? "chevron.right" : "chevron.down")
                                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                        Text(L10n.text(group.title)).lineLimit(1)
                                        Text("\(group.sites.count - hidden.count)/\(group.sites.count)")
                                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityLabel(L10n.text(group.title))
                            } else {
                                HStack(spacing: 4) {
                                    Text(L10n.text(group.title)).lineLimit(1)
                                    Text("\(group.sites.count - hidden.count)/\(group.sites.count)")
                                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Button(L10n.text("Show All")) { setHidden(group.sites, false) }.disabled(hidden.isEmpty)
                            Button(L10n.text("Hide All")) { setHidden(group.sites, true) }.disabled(hidden.count == group.sites.count)
                        }
                        .buttonStyle(.borderless)
                        .textCase(nil)
                    }
                }
            }
            #if os(iOS)
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle(L10n.text("Hide or Show Sources"))
            .confirmationDialog(L10n.text("Hide all %lld sources?", shownTotal), isPresented: $confirmsHideAll, titleVisibility: .visible) {
                Button(L10n.text("Hide All Sources"), role: .destructive) { setHidden(groups.flatMap(\.sites), true) }
            }
            .toolbar {
                if groups.count > 1 {
                    let allExpanded = groups.allSatisfy { expanded.contains($0.id) }
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.text(allExpanded ? "Collapse All" : "Expand All")) {
                            withAnimation(.smooth) {
                                if allExpanded { expanded.removeAll() } else { expanded = Set(groups.map(\.id)) }
                            }
                        }
                        .accessibilityIdentifier("sources.hidden.toggleAll")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold)
                        .accessibilityIdentifier("sources.hidden.done")
                }
                #if os(iOS)
                ToolbarItem(placement: .bottomBar) {
                    Button(L10n.text("Show All Sources")) { setHidden(groups.flatMap(\.sites), false) }.disabled(hiddenCount == 0)
                }
                ToolbarItem(placement: .bottomBar) {
                    // #6015: with a subscription of a hundred sources, keeping ten meant hiding ninety through their
                    // own menus. Hiding them all and ticking the ten back on is the same list, read the other way.
                    Button(L10n.text("Hide All Sources")) { confirmsHideAll = true }.disabled(shownTotal == 0)
                        .accessibilityIdentifier("sources.hidden.hideAll")
                }
                #else
                ToolbarItem(placement: .destructiveAction) {
                    Button(L10n.text("Show All Sources")) { setHidden(groups.flatMap(\.sites), false) }.disabled(hiddenCount == 0)
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(L10n.text("Hide All Sources")) { confirmsHideAll = true }.disabled(shownTotal == 0)
                        .accessibilityIdentifier("sources.hidden.hideAll")
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 600)
        #endif
        #endif
    }
}

#if !os(tvOS)
/// One source in `HiddenSourcesEditor`: a tick while it is shown, its icon and name, and the health dot the
/// source cards show, so the ones that stopped working stand out.
private struct HiddenSourceRow: View {
    @Environment(Store.self) private var store
    let site: Site
    let shown: Bool
    var body: some View {
        let label = SourceLabel(site.name)
        HStack(spacing: 12) {
            Image(systemName: shown ? "checkmark.circle.fill" : "circle").font(.title3)
                .foregroundStyle(shown ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
            SourceIcon(site: site, label: label, size: 32).opacity(shown ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(label.parts[0]).font(.body.weight(.medium)).lineLimit(1)
                        .foregroundStyle(shown ? Color.primary : Color.secondary)
                    SourceHealthDot(status: store.health(of: site))
                }
                // The rest of the name, as on the source's card: a subscription often lists many "漫剧" (#1262).
                if label.parts.count > 1 {
                    Text(label.parts.dropFirst().joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if !shown { Text(L10n.text("Hidden")).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
#endif

/// A source's page. Its name (a button beside it on the Mac) opens the source picker, and the source chosen there takes
/// this page's place rather than a page on top of it (#7177). Apple TV goes back to its list: a cover over a pushed page
/// can freeze tvOS 27 (#272).
struct SiteView: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL
    let jarURL: URL?
    var initialQuery: String = ""
    /// A drive source's folder: the page lists it in place of the source's home.
    var folder: Video? = nil
    /// The source's home as another page already has it (Watch Now's recommendations): shown at once, then refreshed.
    var preview: (videos: [Video], categories: [TVCore.Category], hasRecommendations: Bool)? = nil
    /// The category to open on (a Watch Now category row's heading) instead of the source's home.
    var category: TVCore.Category? = nil
    #if !os(tvOS)
    /// Only the source opened from its subscription's card gets that subscription's settings.
    var subscriptionEntry: SubscriptionEntry? = nil
    #endif
    @State private var switched: Site?
    @State private var choosingSource = false

    var body: some View {
        #if os(tvOS)
        original(switchAction: nil)
        #else
        Group {
            if let switched, let config = store.subscription {
                SiteContentView(site: switched, origin: config.origin, jarURL: config.spiderURL, switchAction: { choosingSource = true }).id(switched.id)
            } else {
                original(switchAction: opensSwitcher ? { choosingSource = true } : nil, fromSubscriptionCard: subscriptionEntry != nil)
            }
        }
        .subscriptionSettings((switched ?? site).key == site.key ? subscriptionEntry : nil)
        .sheet(isPresented: $choosingSource) { picker }
        #endif
    }

    private func original(switchAction: (() -> Void)?, fromSubscriptionCard: Bool = false) -> some View {
        SiteContentView(site: site, origin: origin, jarURL: jarURL, initialQuery: initialQuery, folder: folder,
                        preview: preview, category: category, switchAction: switchAction, fromSubscriptionCard: fromSubscriptionCard)
    }

    #if !os(tvOS)
    /// A drive folder is a place inside its source, not the source.
    private var opensSwitcher: Bool { folder == nil && store.subscription != nil }

    @ViewBuilder private var picker: some View {
        if let config = store.subscription {
            NavigationStack {
                SitesView(pick: { if $0.key != (switched ?? site).key { switched = $0 } },
                          pickable: store.recommendationSites(config), picked: (switched ?? site).key,
                          pickTitle: L10n.text("Switch Source"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.text("Cancel")) { choosingSource = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 620, idealWidth: 760, minHeight: 520, idealHeight: 680)
            #endif
        }
    }
    #endif
}

#if !os(tvOS)
/// A single-column video row on a source page so long titles can be read in full (#4546).
private struct SiteVideoListRow: View {
    let video: Video
    let shape: Double
    @StoredSetting(CoverShapePreference.key) private var coverShapeChoice = CoverShapePreference.automatic

    private var meta: String {
        [video.displayRemarks, video.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let thumbWidth: CGFloat = shape > 1 ? 112 : 68
        HStack(alignment: .top, spacing: 12) {
            Color.clear.aspectRatio(shape, contentMode: .fit)
                .overlay {
                    PosterImage(url: video.poster, headers: video.posterHeaders, symbol: "film",
                                shape: coverShapeChoice.letterboxShape(for: shape).map { CGFloat($0) })
                }
                .frame(width: thumbWidth)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(video.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !meta.isEmpty {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
    }
}
#endif

private struct SiteContentView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let site: Site
    let origin: URL
    let jarURL: URL?
    var initialQuery: String = ""
    /// A drive source's folder: the page lists it in place of the source's home.
    var folder: Video? = nil
    /// The source's home as another page already has it (Watch Now's recommendations): shown at once, then refreshed.
    var preview: (videos: [Video], categories: [TVCore.Category], hasRecommendations: Bool)? = nil
    /// The category to open on (a Watch Now category row's heading) instead of the source's home.
    var category: TVCore.Category? = nil
    var switchAction: (() -> Void)? = nil
    var fromSubscriptionCard = false
    private var canLoad: Bool { site.canBrowse(jarURL: jarURL) }
    private var isIndex: Bool { (site.raw["indexs"]?.int ?? 0) == 1 }
    @State private var browser = CatalogBrowser()
    @State private var covers = CoverShapes()
    /// Settings › Appearance › Cover Shape (#4948): Landscape lays wide covers out whatever the list says.
    @StoredSetting(CoverShapePreference.key) private var coverShapeChoice = CoverShapePreference.automatic
    #if !os(tvOS)
    /// The source whose name and note are being edited (#7202).
    @State private var editsLines = false
    @State private var naming: Site?
    /// Whether this page shows videos in a single-column list so full titles fit (#4546).
    @StoredSetting("site.videos.list") private var listLayout = false
    /// How big the grid's covers are (#1889).
    @StoredSetting(CatalogPosterSize.key) private var posterSize = CatalogPosterSize.medium
    #endif
    /// The source as the subscription shows it now: renamed on this page, it keeps its key and takes the new name.
    private var shownSite: Site { store.subscription?.sites.first { $0.key == site.key } ?? site }
    @State private var query = ""
    /// The search filters picked on this page: the next word is searched with them too, and the bar shows them.
    @State private var searchChoices: [String: String] = [:]
    /// The search filters on screen, which come and go with the search (`lingers`).
    @State private var shownSearchFilters: [CategoryFilter]??
    #if !os(tvOS)
    /// The Mac's search field has the keyboard: Recent Searches show then (#3854).
    @FocusState private var searchFocused: Bool
    #endif
    #if os(tvOS)
    /// The category chips, for the first focus (#3170).
    @FocusState private var contentFocused: Bool
    @State private var focusedOnce = false
    #endif
    /// Whether the list has been scrolled down: the back-to-top button shows then (#3156).
    @State private var scrolled = false
    /// Bumped by pulling the Bilibili source's page down: its rows are asked again (`BilibiliShelves`).
    @State private var bilibiliRefresh = 0
    private static let pageTop = "site.top"
    /// The Bilibili login this page loaded with; signing in or out reloads it with the account's lists.
    @State private var bilibiliLogin = BilibiliAccount.load().cookie
    private var initialLoading: Bool { browser.videos.isEmpty && browser.error == nil && (browser.busy || !browser.loaded) }
    private var client: CatalogClient { CatalogClient(site: site, origin: origin, jarURL: jarURL) }
    @State private var requestTask: Task<Void, Never>?

    private func startRequest(_ operation: @escaping @MainActor () async -> Void) {
        requestTask?.cancel()
        requestTask = Task {
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    /// A source the listener marked music opens as music: its charts and playlists in the Music page's design, a search of
    /// its songs, songs in the music player. A drive folder or a source left to its name keeps the video page.
    private var musicSource: MusicHomeSource? {
        guard folder == nil, SourceMediaKinds.kind(site, origin: origin) == .music else { return nil }
        let source = MusicHomeSource.spider(site, origin: origin)
        return source.isAvailable ? source : nil
    }

    var body: some View {
        if site.isCloudFiles { CloudFilesGuard { page } } else { page }
    }

    @ViewBuilder private var page: some View {
        if let musicSource {
            MusicSourcePage(source: musicSource)
                #if !os(tvOS)
                // A direct opening skips both the subscription's sources page and videoBody.
                .onAppear { if fromSubscriptionCard { SubscriptionUse.note(site.origin(or: origin)) } }
                #endif
        } else {
            videoBody
        }
    }

    private var videoBody: some View {
        Group {
            if !canLoad {
                EmptyResults(symbol: "puzzlepiece.extension", title: site.compatibility,
                             message: site.type != 3 ? L10n.text("This source format is not supported. Choose another source.")
                                : site.runtime == .jar ? L10n.text("This source uses a plugin that requires Android DEX and native libraries. This platform does not yet have the required compatibility layer.\n\n%@", site.api)
                                : site.runtime == .python ? L10n.text("This source requires a Python runtime, which is not available on this platform.")
                                : L10n.text("This source requires a JavaScript engine, which is not supported yet."),
                             fills: true)
                #if os(tvOS)
                .focusable()
                .onExitCommand { dismiss() }
                #endif
            } else if showsBilibiliTVSpace {
                bilibiliTVSpace
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    // A plain VStack: the grid below is the lazy part. A LazyVStack around one long LazyVGrid lost
                    // its place on a fast scroll back up and left the page blank (#3747).
                    VStack(alignment: .leading, spacing: 20) {
                        Color.clear.frame(height: 0).id(Self.pageTop)
                        #if os(tvOS)
                        // The remote's keyboard has no return key, so typing only edits the query; as in
                        // the Search tab, a focusable button below the draft runs the search.
                        let pending = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !pending.isEmpty, pending != browser.query {
                            SearchQueryButton(query: pending) { submitSearch() }
                                .accessibilityIdentifier("site.search.submit")
                        }
                        #else
                        if query.isEmpty, browser.query.isEmpty {
                            SiteRecentSearches(site: site, origin: site.origin(or: origin), focused: searchFocused) { item in query = item; submitSearch() }
                        }
                        #endif
                        if site.isBilibili && !isBilibiliSpace && !BilibiliAccount.load().signedIn { BilibiliSignInBanner() }
                        // An UP主's space (#256): who they are, Follow, and their uploads by order or their collections.
                        if site.isBilibili, let folder, let mid = BilibiliAPI.creator(category: folder.id) {
                            BilibiliSpaceHeader(mid: mid, name: folder.name, client: client,
                                                category: browser.category.isEmpty ? folder.id : browser.category) { id in
                                startRequest { await browser.load(.list(category: id, query: "", page: 1), client: client) }
                            }
                        }
                        #if os(tvOS)
                        // The source's name sits with its categories instead of in a bar pinned over the search field.
                        if folder == nil, !isBilibiliSpace {
                            HStack(spacing: 24) {
                                Text(site.name).font(.system(size: 30, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                                // This page shows no toolbar on Apple TV.
                                if site.mayListDriveLines { SourceLineRuleButton(site: site, origin: origin) }
                            }
                            .focusSection()
                        }
                        #endif
                        #if os(tvOS)
                        if !browser.categories.isEmpty {
                            // Prefer the categories when they load (#3170). Search is one swipe up.
                            categoryBar().focused($contentFocused)
                        } else if initialLoading && folder == nil { ChipSkeletonRow() }
                        #endif
                        if browser.query.isEmpty, let current = browser.categories.first(where: { $0.id == browser.category }), !current.filters.isEmpty {
                            CategoryFilterBar(filters: current.filters, choices: browser.filters,
                                              memoryKey: categoryPinScope + "|" + current.id) { choices in
                                startRequest { await browser.load(.list(category: current.id, query: "", page: 1, filters: choices), client: client) }
                            }
                        }
                        // A search's own filters (Bilibili: sort, publish time, length, zone), where a category shows its.
                        if let filters = shownSearchFilters ?? searchFilters {
                            CategoryFilterBar(filters: filters, choices: browser.query.isEmpty ? searchChoices : browser.filters,
                                              memoryKey: categoryPinScope + "|search") { narrowSearch($0) }
                                .transition(ContinuousMotion.panelTransition)
                        }
                        // The Bilibili source's home (#256): rows of the account's lists, live rooms and popular videos above
                        // the recommendations.
                        if site.isBilibili, folder == nil, browser.query.isEmpty, browser.category.isEmpty {
                            BilibiliShelves(client: client, ready: browser.loaded && !browser.videos.isEmpty, login: bilibiliLogin,
                                            onRefresh: {
                                                // The refreshed rows sit further down the page: go back to the top, where
                                                // they are seen (#7491). The recommendations under the heading are asked
                                                // again too, as the button beside them says.
                                                withAnimation(.smooth) { proxy.scrollTo(Self.pageTop, anchor: .top) }
                                                startRequest { await home() }
                                            }, refreshToken: bilibiliRefresh) { id in
                                startRequest { await browser.load(.list(category: id, query: "", page: 1), client: client) }
                            }
                        }
                        // Not over a page of lists (a source's charts): those open, as the titles in them are searched for.
                        if isIndex && browser.videos.contains(where: \.namesTitle) {
                            Text(L10n.text("Choose a title to find it across your sources.")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if browser.busy {
                            LoadingCard { .source(site, origin: origin, title: L10n.text("Loading source content…")) }
                        }
                        if initialLoading { PosterSkeletonGrid(landscape: expectsBilibiliTiles, size: gridSize).loadingFocus { dismiss() } }
                        if let error = browser.error {
                            let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
                            // A drive that refused its saved sign-in says so and leads to signing in again (#8208); a
                            // server's password isn't kept in Cloud Drive Accounts, so servers keep the plain error.
                            let expired = browser.errorNeedsDriveSignIn ? CloudProvider.expired(site, store) : nil
                            ErrorState(
                                title: expired == nil ? L10n.text("Unable to load this source") : L10n.text("Sign-In Expired"),
                                message: expired.map { L10n.text("%@ no longer accepts the saved sign-in. Sign in again to keep browsing its files.", $0.name) } ?? shown.message,
                                details: shown.details,
                                symbol: expired == nil ? "exclamationmark.triangle.fill" : "person.crop.circle.badge.exclamationmark.fill",
                                retry: { startRequest { await browser.load(browser.request, client: client) } },
                                goBack: { dismiss() },
                                busy: browser.busy,
                                signInAgain: expired
                            )
                            .padding(.vertical, browser.videos.isEmpty ? 24 : 8)
                            // Signing in again saves the drive's accounts: the page loads again behind Cloud Drive
                            // Accounts, so coming back shows the files.
                            .onReceive(NotificationCenter.default.publisher(for: CloudFiles.drivesChanged)) { _ in
                                guard browser.errorNeedsDriveSignIn, !browser.busy else { return }
                                startRequest { await browser.load(browser.request, client: client) }
                            }
                        }
                        if browser.videos.isEmpty && browser.loaded && !browser.busy && browser.error == nil {
                            if let filters = searchFilters, CategoryFilterMemory.validated(browser.filters, for: filters) != CategoryFilter.initialChoices(filters) {
                                EmptyResults(symbol: "film", title: L10n.text("No Videos"), message: L10n.text("Try another title or change your filters."),
                                             action: L10n.text("Reset Filters"), actionSymbol: "xmark") { narrowSearch(CategoryFilter.initialChoices(filters)) }
                            } else {
                                EmptyResults(symbol: "film", title: L10n.text("No Videos"), message: L10n.text("Try selecting a category or searching."))
                            }
                        }
                        let landscape = showsBilibiliTiles
                        let shape = coverShape
                        Group {
                            #if !os(tvOS)
                            if showsList {
                                // One title a row on a phone, its name in full; side by side where rows fit, as Global Search.
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: Layout.gridSpacing, alignment: .top)], spacing: 4) {
                                    ForEach(browser.videos) { video in
                                        Group {
                                            if isIndex && video.namesTitle {
                                                Button { store.searchVideos(video.name) } label: { SiteVideoListRow(video: video, shape: shape) }
                                            } else {
                                                RouteLink { CatalogDestination(video: video, client: client) } label: { SiteVideoListRow(video: video, shape: shape) }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .onAppear { loadMore(after: video) }
                                    }
                                }
                                .transition(ContinuousMotion.panelTransition)
                            } else {
                                videoGrid(landscape: landscape, shape: shape).transition(ContinuousMotion.panelTransition)
                            }
                            #else
                            videoGrid(landscape: landscape, shape: shape)
                            #endif
                        }
                        .onChange(of: coverKey, initial: true) { _, key in covers.show(key) }
                        .opacity(browser.busy && !browser.videos.isEmpty ? 0.55 : 1).animation(.smooth, value: browser.busy)
                        if !browser.videos.isEmpty && (site.isTelegram || browser.hasMore || browser.loadingMore || browser.moreError != nil) {
                            // A focus section, so moving down from a cover in any column reaches Load More or Try Again.
                            loadMoreFooter.tvFocusSection()
                        }
                    }.pageContainer()
                    .lingers(searchFilters, in: $shownSearchFilters)
                }
                .scrolledDown(past: 120, into: $scrolled)
                #if os(macOS)
                // Another category's covers, or the first ones.
                .macCrossfade(browser.videos.first?.id)
                #endif
                #if os(tvOS)
                // Back from down the poster wall comes back to the top category row first (#9177), so switching
                // category does not mean leaving the source and waiting for it to load all over again. Only Back
                // with focus already on that row leaves. A source with no categories has no stop, so it exits as
                // before; the loading and error states have their own `onExitCommand` closer to the focus.
                .onExitCommand {
                    guard !browser.categories.isEmpty else { dismiss(); return }
                    if contentFocused { dismiss(); return }
                    proxy.scrollTo(Self.pageTop, anchor: .top)
                    // Let the scroll land first, so a category row far off-screen is within the focus engine's reach.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(80))
                        contentFocused = true
                    }
                }
                #endif
                #if !os(tvOS)
                // Pull the Bilibili source's page down for new recommendations (#7491), as the button by their heading
                // does: the rows and the recommendations on its home, or the list a category or search shows.
                // The pull's own task is cancelled once the page empties for the new answer (the scroll view's content
                // changes under it): the load stopped there and the skeleton stayed for good. The load runs on the
                // page's request task instead, and the pull's spinner waits for it.
                // Before the pinned strip: attached outside it, the strip could be pulled down too.
                .refreshable(if: site.isBilibili) {
                    startRequest {
                        if folder == nil, browser.query.isEmpty, browser.category.isEmpty {
                            bilibiliRefresh += 1
                            await home()
                        } else {
                            await browser.load(browser.request, client: client)
                        }
                    }
                    await requestTask?.value
                }
                // Keep source categories above the scrolling posters (#1710). The safe-area bar reserves its own
                // space and does not wrap the long lazy grid in a lazy stack (which caused the blank page in #3747).
                // The filters, source notices, and other content still scroll; only the category strip stays.
                .topBar(hardEdge: true) {
                    pinnedCategoryBar { proxy.scrollTo(Self.pageTop, anchor: .top) }
                }
                // A floating back-to-top button once scrolled down (#3156). Not on tvOS: a button appearing
                // in the corner would steal the remote's focus while scrolling.
                .overlay(alignment: .bottomTrailing) {
                    if scrolled {
                        Button { withAnimation(.smooth) { proxy.scrollTo(Self.pageTop, anchor: .top) } } label: {
                            Image(systemName: "arrow.up").font(.headline.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(16)
                        .accessibilityLabel(L10n.text("Back to Top"))
                        .transition(.opacity)
                    }
                }
                #endif
                .browseSearchable(text: Binding(get: { query }, set: { value in
                    query = value
                    if value.isEmpty && !browser.query.isEmpty { startRequest { await home() } }
                }), prompt: L10n.text("Search videos"), endsWhenIdle: true, onSubmit: { submitSearch() })
                #if os(macOS)
                .searchFieldFocused($searchFocused)
                #endif
                }
            }
        }
        #if os(tvOS)
        .defaultFocus($contentFocused, true, priority: .userInitiated)
        .onChange(of: browser.categories.isEmpty) { _, empty in
            if !empty, query.isEmpty, !focusedOnce { focusedOnce = true; contentFocused = true }
        }
        #endif
        .onDisappear { requestTask?.cancel(); browser.cancel() }
        .toolbar {
            // Handed the store: UIKit can size a bar item before SwiftUI gives it the page's environment, and these
            // buttons read Store first thing (a TestFlight crash on iPhone).
            if !showsBilibiliTVSpace {
                Group {
                    PinSourceButton(site: site, origin: origin)
                    HideSourceButton(site: site, origin: origin)
                    #if !os(tvOS)
                    Menu {
                        if offersList {
                            Button { withAnimation(ContinuousMotion.settle) { listLayout.toggle() } } label: {
                                Label(L10n.text(listLayout ? "Show as Grid" : "Show as List"), menuIcon: listLayout ? "square.grid.2x2" : "list.bullet")
                            }
                            .accessibilityIdentifier("source.layout")
                            if !listLayout {
                                Picker(L10n.text("Poster Size"), menuIcon: "square.grid.3x3",
                                       selection: Binding(get: { posterSize }, set: { size in withAnimation(ContinuousMotion.settle) { posterSize = size } })) {
                                    ForEach(CatalogPosterSize.allCases) { size in
                                        switch size {
                                        case .large: Text(L10n.text("Large")).tag(size)
                                        case .medium: Text(L10n.text("Medium")).tag(size)
                                        case .small: Text(L10n.text("Small")).tag(size)
                                        }
                                    }
                                }
                                .pickerStyle(.menu)
                                .accessibilityIdentifier("source.posterSize")
                            }
                        }
                        // Its own name and note (#7202), with the subscription's name beside them.
                        Button { naming = shownSite } label: { Label(L10n.text("Name & Note"), menuIcon: "pencil") }
                            .accessibilityIdentifier("source.alias." + site.key)
                        if site.mayListDriveLines {
                            Button { editsLines = true } label: { Label(L10n.text("Cloud Drive Lines"), menuIcon: "arrow.up.arrow.down") }
                                .accessibilityIdentifier("source.lines." + site.key)
                        }
                        SourceHistoryMenu(site: site, origin: origin)
                    } label: {
                        Label(L10n.text("More"), toolbarIcon: "ellipsis")
                    }
                    .accessibilityIdentifier("source.more")
                    #endif
                    if site.isTelegram { TelegramPromosButton(site: site) }
                }
                .environment(store)
            }
        }
        #if os(iOS)
        .toolbar {
            if showsTopTitle, !isBilibiliSpace, let switchAction {
                ToolbarItem(placement: .principal) {
                    Button(action: switchAction) { sourceSwitchLabel }.buttonStyle(.plain)
                }
            }
        }
        #elseif os(macOS)
        .toolbar {
            // The window's title is the source's name already.
            if let switchAction {
                ToolbarItem {
                    Button(action: switchAction) { Label(L10n.text("Switch Source"), systemImage: "arrow.left.arrow.right") }
                        .help(L10n.text("Switch Source"))
                        .accessibilityIdentifier("site.switchSource")
                }
            }
        }
        #endif
        .screenBackdrop()
        .onAppear {
            // Its subscription moves to the front of the Sources shelf.
            SubscriptionUse.note(site.provenance?.origin ?? origin)
            guard site.isBilibili, browser.loaded else { return }
            let login = BilibiliAccount.load().cookie
            if login != bilibiliLogin { bilibiliLogin = login; query = ""; startRequest { await home(); await browser.loadCategories(client: client) } }
        }
        // An UP主's space names them in its hero; a title over it only repeated it.
        #if !os(tvOS)
        .sheet(item: $naming) { SourceAliasEditor(site: $0, origin: origin) }
        #if !os(tvOS)
        .sheet(isPresented: $editsLines) { SourceLineRulePage(site: site, origin: origin) }
        #endif
        #endif
        // Under the viewer's name for it, renamed here too (#7202).
        .screenTitle(isBilibiliSpace ? "" : folder?.name ?? shownSite.name, shown: showsTopTitle).task {
            store.searchModel.suspend()
            if let preview, folder == nil, initialQuery.isEmpty {
                if category != nil { browser.seed(categories: preview.categories, hasRecommendations: preview.hasRecommendations) }
                else { browser.seed(videos: preview.videos, categories: preview.categories) }
            }
            if canLoad && !browser.loaded {
                if browser.request != .home {
                    await browser.load(browser.request, client: client)
                } else if let category, folder == nil, initialQuery.isEmpty {
                    // As choosing its chip does; the chips come from Watch Now, or from the home when it had none.
                    let filters = CategoryFilter.initialChoices(category.filters)
                    await browser.load(.list(category: category.id, query: "", page: 1, filters: filters), client: client)
                    await browser.loadCategories(client: client)
                } else if initialQuery.isEmpty {
                    await home()
                    // With categories pinned the page opens the first pin, not the home.
                    if folder == nil, let pin = store.pinnedTabs.firstPinned(orderedCategories, scope: categoryPinScope, id: \.id) {
                        let filters = CategoryFilter.initialChoices(pin.filters)
                        await browser.load(.list(category: pin.id, query: "", page: 1, filters: filters), client: client)
                    }
                    #if DEBUG
                    // `-qaCategory <type id>` opens that category with its opening filters, as a tap does, for screenshots.
                    if let category = UserDefaults.standard.string(forKey: "qaCategory") {
                        let filters = CategoryFilter.initialChoices(browser.categories.first { $0.id == category }?.filters ?? [])
                        await browser.load(.list(category: category, query: "", page: 1, filters: filters), client: client)
                    }
                    // `-qaSearchDraft <text>` types a query without running it, for the remote's Search button.
                    if let draft = UserDefaults.standard.string(forKey: "qaSearchDraft") { query = draft }
                    #endif
                }
                else { query = initialQuery; await search(); await browser.loadCategories(client: client) }
            }
        }
    }
    /// The shape of the shown list's covers (#3622): what the source gives the category, the answer or itself, else what
    /// the first covers to load showed; posters when nothing tells. Cover Shape › Landscape makes it wide (#4948).
    private var coverShape: Double {
        let category = browser.query.isEmpty ? browser.categories.first { $0.id == browser.category }?.coverRatio : nil
        return coverShapeChoice.shape(category ?? browser.coverRatio ?? site.coverRatio ?? covers.sampled)
    }
    /// The shown list, for `covers`: this source's home, folder, category or search.
    private var coverKey: String {
        [origin.absoluteString, site.key, folder?.id ?? "", browser.category, browser.query].joined(separator: "\u{1}")
    }
    private func videoGrid(landscape: Bool, shape: Double) -> some View {
        LazyVGrid(columns: landscape ? BilibiliVideoTile.columns : Layout.coverColumns(shape, size: gridSize), spacing: Layout.gridRowSpacing) {
            ForEach(browser.videos) { video in
                Group {
                    #if os(tvOS)
                    // These entries show a QR for the worker's loopback server as their poster. Offer a
                    // phone session instead. Other entries can still open one from their detail page.
                    if site.isCatPawOpen && ["openInternalWebsite", "config-center"].contains(video.id) {
                        PhonePanelButton(client: client, videoID: video.id)
                    } else {
                        catalogTile(video, landscape: landscape, shape: shape)
                    }
                    #else
                    catalogTile(video, landscape: landscape, shape: shape)
                    #endif
                }
                .onAppear { loadMore(after: video) }
            }
        }
        .levelsPosterTitles(allowsFullTitles: true)
    }
    @ViewBuilder private func catalogTile(_ video: Video, landscape: Bool, shape: Double) -> some View {
        // An index source (a ranking or list site) names titles; other sources play them. Its
        // lists (a chart, a playlist) open as lists of their titles (#3739).
        if isIndex && video.namesTitle {
            Button { store.searchVideos(video.name) } label: { cover(video, shape: shape) }.cardButton()
        } else if landscape {
            RouteLink { CatalogDestination(video: video, client: client) } label: { BilibiliVideoTile(video: video, width: nil) }.cardButton()
        } else if site.isCloudFiles, let file = CloudFilesSource.file(of: video) {
            // A drive's folders and videos with the posters their names find (#880).
            CloudPosterLink(file: file, client: client, parent: folder?.name) { CatalogDestination(video: video, client: client) }
        } else {
            RouteLink { CatalogDestination(video: video, client: client) } label: { cover(video, shape: shape) }.cardButton()
        }
    }

    /// The last title coming on screen appends the next page, so scrolling never stops at a page boundary. A failed page
    /// waits for the footer's Retry instead.
    private func loadMore(after video: Video) {
        guard browser.moreError == nil, video.id == browser.videos.last?.id else { return }
        Task { await loadMore() }
    }
    #if !os(tvOS)
    /// A source page in rows (#4546). Bilibili's wide tiles and a drive's posters have layouts of their own.
    private var offersList: Bool { !showsBilibiliTiles && !site.isCloudFiles }
    private var showsList: Bool { listLayout && offersList }
    #endif
    /// The size chosen for the grid; the layouts that have no list keep their own.
    private var gridSize: CatalogPosterSize {
        #if os(tvOS)
        return .medium
        #else
        return offersList ? posterSize : .medium
        #endif
    }
    private func cover(_ video: Video, shape: Double) -> PosterCard {
        let key = coverKey, listed = browser.videos.count, covers = covers
        var card = PosterCard(video: video, shape: shape) { aspect in covers.add(aspect, id: video.id, listed: listed, key: key) }
        // Which titles are favorites already, seen while browsing (#10487). An index source only names titles.
        if !(isIndex && video.namesTitle) {
            card.favorite = store.favorites.contains(.video(FavoriteVideo(origin: client.origin, site: client.site, video: video)))
        }
        return card
    }
    #if os(iOS)
    private var sourceSwitchLabel: some View {
        HStack(spacing: 4) {
            Text(shownSite.name).font(.headline).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        .accessibilityLabel(L10n.text("Switch Source") + ": " + shownSite.name)
        .accessibilityIdentifier("site.switchSource")
    }
    #endif
    private var showsTopTitle: Bool {
        #if os(tvOS)
        false
        #else
        !showsBilibiliTVSpace
        #endif
    }
    /// Every category in the viewer's order once they have arranged the row (#4157), hidden ones
    /// included; until then the pinned ones first, in pin order, and the rest in the source's order.
    private var categoryPinScope: String { PinnedTabs.scope(site: site, origin: origin) }
    private var allCategories: [TVCore.Category] {
        let listed = browser.categories.filter { !($0.isRecommendations && browser.hasRecommendations) }
        return store.tabLayout.hasOrder(scope: categoryPinScope)
            ? store.tabLayout.arrange(listed, scope: categoryPinScope, id: \.id)
            : store.pinnedTabs.arrange(listed, scope: categoryPinScope, id: \.id)
    }
    /// The categories the row shows: `allCategories` without the ones the viewer hid.
    private var orderedCategories: [TVCore.Category] {
        allCategories.filter { !store.tabLayout.isHidden(scope: categoryPinScope, id: $0.id) }
    }
    #if !os(tvOS)
    @ViewBuilder private func pinnedCategoryBar(onSelect: @escaping () -> Void) -> some View {
        if !browser.categories.isEmpty || (initialLoading && folder == nil) {
            Group {
                if browser.categories.isEmpty { ChipSkeletonRow() }
                else {
                    HStack(spacing: 8) {
                        categoryBar(onSelect: onSelect)
                        if orderedCategories.count > 4 { allCategoriesMenu(onSelect: onSelect) }
                    }
                }
            }
            .padding(.horizontal, Layout.gutter)
            .padding(.vertical, 8)
            .frame(maxWidth: Layout.maxWidth)
            .frame(maxWidth: .infinity)
        }
    }

    /// Every category at once, for a source with more than the row shows (#1937): it opens from the row's end, as the
    /// groups' does on Switch Source.
    private func allCategoriesMenu(onSelect: @escaping () -> Void) -> some View {
        // Nothing is ticked while a search shows; "" is the source's home, as in `browser.category`.
        let chosen = Binding<String?>(get: { browser.query.isEmpty ? browser.category : nil }, set: { id in
            guard let id else { return }
            onSelect()
            query = ""
            if let item = orderedCategories.first(where: { $0.id == id }) {
                let filters = CategoryFilter.initialChoices(item.filters)
                startRequest { await browser.load(.list(category: id, query: "", page: 1, filters: filters), client: client) }
            } else {
                startRequest { await home() }
            }
        })
        return Menu {
            Picker(L10n.text("Categories"), selection: chosen) {
                if browser.hasRecommendations { Text(L10n.text("Recommendations")).tag(String?.some("")) }
                ForEach(orderedCategories) { item in Text(verbatim: ContentText.display(item.name)).tag(String?.some(item.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                .glassSurface(.regular.interactive(), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.text("Categories"))
        .accessibilityIdentifier("site.categories.all")
    }
    #endif

    /// This category as a Watch Now row, as Edit Watch Now's picker makes it (#7226).
    private func watchNowRow(_ category: TVCore.Category) -> String {
        WatchNowLayout.customRow(site, origin: origin, kind: .category, value: category.id, title: category.name)
    }

    private func categoryBar(onSelect: @escaping () -> Void = {}) -> some View {
        // Worked out once per drawing, not again for every chip and its menu.
        let scope = categoryPinScope
        let all = allCategories
        let allIDs = all.map(\.id)
        let orderedCategories = all.filter { !store.tabLayout.isHidden(scope: scope, id: $0.id) }
        let visibleIDs = orderedCategories.map(\.id)
        let hiddenCategories = all.filter { store.tabLayout.isHidden(scope: scope, id: $0.id) }
        return ChipRow(scrollTo: browser.query.isEmpty ? browser.category : nil) {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    if browser.hasRecommendations {
                        Chip(title: L10n.text("Recommendations"), selected: browser.query.isEmpty && browser.category.isEmpty) {
                            onSelect()
                            query = ""
                            startRequest { await home() }
                        }
                    }
                    // The source's own "推荐" category beside the chip above would be a second chip with the same name
                    // (#2209). Without home videos there is no chip above, and the source's category stays: the page
                    // opens on it.
                    ForEach(Array(orderedCategories.enumerated()), id: \.element.id) { index, item in
                        let pinned = store.pinnedTabs.contains(scope: scope, id: item.id)
                        Chip(title: ContentText.display(item.name), selected: browser.query.isEmpty && browser.category == item.id, symbol: pinned ? "pin.fill" : nil) {
                            onSelect()
                            query = ""
                            let filters = CategoryFilter.initialChoices(item.filters)
                            startRequest { await browser.load(.list(category: item.id, query: "", page: 1, filters: filters), client: client) }
                        }
                        .id(item.id)
                        .tabLayoutMenu(pinned: pinned, canMoveLeft: index > 0, canMoveRight: index < orderedCategories.count - 1,
                                       onWatchNow: store.watchNowLayout.containsCustom(watchNowRow(item)),
                                       onDiscover: store.watchNowLayout.containsDiscoverCustom(watchNowRow(item)), pin: {
                            store.pinnedTabs.toggle(scope: scope, id: item.id)
                            // In an arranged row the pin also takes the front place, as it does unarranged.
                            if !pinned, store.tabLayout.hasOrder(scope: scope) {
                                store.tabLayout.saveOrder(scope: scope, ids: [item.id] + allIDs.filter { $0 != item.id })
                            }
                            // Pinning selects the tab too: the strip scrolls its new front spot into view.
                            if !pinned {
                                onSelect()
                                query = ""
                                let filters = CategoryFilter.initialChoices(item.filters)
                                startRequest { await browser.load(.list(category: item.id, query: "", page: 1, filters: filters), client: client) }
                            }
                        }, move: { offset in
                            store.tabLayout.move(scope: scope, id: item.id, by: offset, current: allIDs, visible: visibleIDs)
                        }, watchNow: {
                            // The same row Edit Watch Now's category picker adds (#7226), from where the
                            // category is being looked at instead of through the editor.
                            let row = watchNowRow(item)
                            if store.watchNowLayout.containsCustom(row) { store.watchNowLayout.remove(row) }
                            else { store.watchNowLayout.addCustom([row], sections: HomeSection.rowIDs) }
                        }, discover: {
                            store.watchNowLayout.toggleDiscoverCustom(watchNowRow(item))
                        }, hide: {
                            store.tabLayout.setHidden(scope: scope, id: item.id, true, current: allIDs)
                            // Hiding the open category leaves its list under no chip: go home instead.
                            if browser.category == item.id {
                                onSelect()
                                query = ""
                                startRequest { await home() }
                            }
                        })
                    }
                    if !hiddenCategories.isEmpty { hiddenCategoryMenu(hiddenCategories, scope: scope, current: allIDs) }
                }
            }.padding(.vertical, 4)
        }
    }

    /// The row's hidden chips, to bring one (or all) back (#4157).
    @ViewBuilder private func hiddenCategoryMenu(_ hidden: [TVCore.Category], scope: String, current: [String]) -> some View {
        Menu {
            ForEach(hidden) { item in
                Button(item.name) { store.tabLayout.setHidden(scope: scope, id: item.id, false, current: current) }
            }
            Divider()
            Button(L10n.text("Show All")) { store.tabLayout.showAll(scope: scope) }
        } label: {
            #if os(tvOS)
            Text(L10n.text("Hidden"))
            #else
            FilterChipLabel(title: L10n.text("Hidden"))
            #endif
        }
        #if os(tvOS)
        .menuStyle(.button)
        .buttonStyle(DiscoverTVChipStyle(active: false))
        #endif
        .accessibilityIdentifier("site.categories.hidden")
    }

    @ViewBuilder private var loadMoreFooter: some View {
        if let message = browser.moreError {
            VStack(spacing: 12) {
                Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(L10n.text("Try Again")) { startRequest { await loadMore() } }
                    .controlButton()
                    .accessibilityIdentifier("site.loadMore.retry")
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
        } else if browser.loadingMore {
            ProgressView(L10n.text("Loading…")).appControlSize(.large)
                .frame(maxWidth: .infinity).padding(.vertical, 24)
                .accessibilityLabel(L10n.text("Loading…"))
        } else if browser.hasMore {
            Button(L10n.text("Load More")) { startRequest { await loadMore() } }
                .controlButton()
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .accessibilityIdentifier("site.loadMore")
        } else if site.isTelegram && !browser.busy {
            Text(L10n.text("No more videos"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
        }
    }
    private func home() async { await browser.load(folder.map { .list(category: $0.id, query: "", page: 1) } ?? .home, client: client) }
    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { await home() }
        else {
            await browser.load(.list(category: nil, query: text, page: 1, filters: CategoryFilterMemory.validated(searchChoices, for: browser.searchFilters)), client: client)
            // A folder, or a page opened on a category from Watch Now, hasn't asked for the home that names them. A page
            // opened on a search asks for it next, for its categories.
            if folder != nil || !browser.categories.isEmpty { await browser.loadSearchFilters(client: client) }
        }
    }
    /// The filters over the shown search; nil without a search, or for a source whose search takes none.
    private var searchFilters: [CategoryFilter]? { browser.query.isEmpty || browser.searchFilters.isEmpty ? nil : browser.searchFilters }
    /// Searches the shown words again with these filters, from the first page.
    private func narrowSearch(_ choices: [String: String]) {
        guard !browser.query.isEmpty else { return }
        searchChoices = choices
        startRequest { await browser.load(.list(category: nil, query: browser.query, page: 1, filters: choices), client: client) }
    }
    private func loadMore() async { await browser.loadMore(client: client) }
    /// A search the viewer asked for: it joins this source's own Recent Searches (#9380).
    private func submitSearch() {
        // Apple TV shows no Recent Searches on a source's page, so nothing is kept there. By the source's own subscription:
        // the page's origin is the first subscription's, which another source with the same key may share.
        #if !os(tvOS)
        store.rememberVideoSearch(query, site: (origin: site.origin(or: origin), key: site.sourceKey))
        #endif
        startRequest { await search() }
    }
}

#if !os(tvOS)
/// A source page's Recent Searches (#9380): this source's own list, apart from Global
/// Search's. Shown while the search field is up and empty, so the page itself opens as before.
private struct SiteRecentSearches: View {
    let site: Site
    let origin: URL
    /// The Mac's toolbar field has the keyboard; it sets no `isSearching`.
    var focused = false
    let pick: (String) -> Void
    @AppStorage private var historyData: Data
    init(site: Site, origin: URL, focused: Bool = false, pick: @escaping (String) -> Void) {
        self.site = site; self.origin = origin; self.focused = focused; self.pick = pick
        _historyData = AppStorage(wrappedValue: Data(),
                                  SearchHistory.siteKey(origin: origin, siteKey: site.sourceKey),
                                  store: Profiles.shared.currentDefaults)
    }
    #if os(iOS)
    @Environment(\.isSearching) private var isSearching
    #endif
    var body: some View {
        #if os(iOS)
        let shown = isSearching
        #else
        let shown = focused
        #endif
        if shown {
            let past = SearchHistory.decode(historyData)
            RecentSearches(history: past, clear: { historyData = Data() },
                           remove: { historyData = SearchHistory.encode(SearchHistory.removing($0, from: past)) }, pick: pick)
        }
    }
}
#endif

/// Settings › Appearance & Tab Bar › Expand Category Filters (#2113): off (the default) a category's filters
/// are one menu chip per group, as they have always been; on, each group is a row of its choices, as other
/// TVBox clients lay multi-level filters out. iPhone and iPad only for now: the Mac's popovers and Apple TV's
/// focus-driven menus keep the chips.
enum CategoryFilterRows {
    static let key = "showsCategoryFilterRows"
}

/// A category's filters (TVBox `filters`: 类型, 地区, 年份…) drawn as Discover's catalog search draws its own: one
/// "地区：全部 ⌄" chip per filter. On the Mac a chip opens a popover of choices, on iPhone, iPad and Apple TV a
/// menu; on iPhone and iPad the viewer can instead expand each group into a row of its choices (#2113). Each
/// choice reloads the category from its first page.
struct CategoryFilterBar: View {
    let filters: [CategoryFilter]
    let choices: [String: String]
    /// Where the last picked set is remembered (#10339); nil remembers nothing.
    var memoryKey: String? = nil
    let choose: ([String: String]) -> Void
    @State private var lastUsed: [String: String]?
    #if os(macOS)
    @State private var open: String?
    #endif
    #if os(iOS)
    @AppStorage(CategoryFilterRows.key) private var expandsRows = false
    /// The long filter whose choices are being searched (#11007, item 5), shown as a sheet: a menu
    /// cannot hold a search box, so a searchable filter's chip opens this instead of its menu.
    @State private var searching: CategoryFilter?
    #endif

    private func value(_ filter: CategoryFilter) -> String { choices[filter.key] ?? filter.initial }
    private func changed(_ filter: CategoryFilter) -> Bool { value(filter) != filter.initial }
    private var anyChanged: Bool { filters.contains(where: changed) }
    private func title(_ filter: CategoryFilter) -> String {
        let current = value(filter)
        let choice = filter.options.first { $0.value == current }?.name ?? current
        // The "all" choice a source names after the filter itself reads once, not 全部剧情：全部剧情.
        return filter.name.isEmpty || choice == filter.name ? choice : filter.name + "：" + choice
    }
    private func pick(_ filter: CategoryFilter, _ option: String) {
        guard value(filter) != option else { return }
        var next = choices
        next[filter.key] = option
        if let memoryKey {
            CategoryFilterMemory.save(next, for: filters, scope: memoryKey)
            lastUsed = CategoryFilterMemory.last(for: filters, scope: memoryKey)
        }
        choose(next)
    }
    private func reset() { choose(CategoryFilter.initialChoices(filters)) }
    /// The remembered set, while it isn't the one already showing.
    private var offeredLast: [String: String]? {
        guard let lastUsed, filters.contains(where: { value($0) != lastUsed[$0.key] }) else { return nil }
        return lastUsed
    }
    private func loadLast() {
        lastUsed = memoryKey.flatMap { CategoryFilterMemory.last(for: filters, scope: $0) }
    }

    var body: some View {
        #if os(macOS)
        DiscoverChipFlow(spacing: 8) {
            ForEach(filters) { filter in
                Button { open = open == filter.key ? nil : filter.key } label: { FilterChipLabel(title: title(filter), open: open == filter.key) }
                    .buttonStyle(.plain)
                    .popover(isPresented: Binding(get: { open == filter.key }, set: { if !$0, open == filter.key { open = nil } }), arrowEdge: .bottom) {
                        panel(filter)
                    }
                    .accessibilityIdentifier("site.filter.\(filter.key)")
            }
            if let offeredLast {
                Button { choose(offeredLast) } label: {
                    Label(L10n.text("Last Filters"), systemImage: "clock.arrow.circlepath").font(.system(size: 13)).padding(.horizontal, 12).frame(height: 30)
                        .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("site.filters.last")
            }
            if anyChanged {
                Button(action: reset) {
                    Label(L10n.text("Reset Filters"), systemImage: "xmark").font(.system(size: 13)).padding(.horizontal, 12).frame(height: 30)
                        .contentShape(Capsule())
                }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityIdentifier("site.filters.reset")
            }
        }
        .accessibilityIdentifier("site.filters")
        .onChange(of: memoryKey, initial: true) { loadLast() }
        #if DEBUG
        // `-qaOpenFilter <key>` opens that filter's choices, for screenshots.
        .task { if let key = UserDefaults.standard.string(forKey: "qaOpenFilter") { try? await Task.sleep(for: .seconds(1)); open = key } }
        #endif
        #elseif os(tvOS)
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(filters) { filter in
                    Menu { picker(filter) } label: { Text(title(filter)) }
                        .menuStyle(.button)
                        .buttonStyle(DiscoverTVChipStyle(active: changed(filter)))
                        .accessibilityIdentifier("site.filter.\(filter.key)")
                }
                if let offeredLast {
                    Button { choose(offeredLast) } label: { Label(L10n.text("Last Filters"), systemImage: "clock.arrow.circlepath") }
                        .buttonStyle(DiscoverTVChipStyle(active: false))
                        .accessibilityIdentifier("site.filters.last")
                }
                if anyChanged {
                    Button(action: reset) { Label(L10n.text("Reset Filters"), systemImage: "xmark") }
                        .buttonStyle(DiscoverTVChipStyle(active: false))
                        .accessibilityIdentifier("site.filters.reset")
                }
            }.padding(.vertical, 16)
        }
        .scrollIndicators(.hidden).scrollClipDisabled().focusSection()
        .accessibilityIdentifier("site.filters")
        .onChange(of: memoryKey, initial: true) { loadLast() }
        #else
        if expandsRows {
            expandedRows
        } else {
            ScrollView(.horizontal) {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(filters) { filter in
                            if filter.isSearchable {
                                Button { searching = filter } label: { FilterChipLabel(title: title(filter)) }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("site.filter.\(filter.key)")
                            } else {
                                Menu { picker(filter) } label: { FilterChipLabel(title: title(filter)) }
                                    .accessibilityIdentifier("site.filter.\(filter.key)")
                            }
                        }
                        if let offeredLast {
                            Button { choose(offeredLast) } label: {
                                Label(L10n.text("Last Filters"), systemImage: "clock.arrow.circlepath")
                                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 12).frame(height: 38)
                                    .glassSurface(.regular, in: Capsule())
                            }
                            .accessibilityIdentifier("site.filters.last")
                        }
                        if anyChanged {
                            Button(action: reset) { Image(systemName: "xmark").frame(width: 38, height: 38).glassSurface(.regular, in: Circle()) }
                                .accessibilityLabel(L10n.text("Reset Filters")).accessibilityIdentifier("site.filters.reset")
                        }
                    }
                }
            }
            .scrollIndicators(.hidden).scrollClipDisabled().frame(height: 38)
            .tint(.primary)
            .accessibilityIdentifier("site.filters")
            .onChange(of: memoryKey, initial: true) { loadLast() }
            .sheet(item: $searching) { filter in
                CategoryFilterSearchSheet(filter: filter, selected: value(filter)) { pick(filter, $0) }
            }
        }
        #endif
    }

    #if os(iOS)
    /// The expanded form (#2113): one row per filter group — its name, then its choices as chips in a strip
    /// that scrolls sideways, the chosen one filled — as other TVBox clients draw multi-level filters, so
    /// every choice is in sight without opening a menu per group. A tap picks through the same `pick` the
    /// menus use, and the strip keeps the chosen chip in view, as the category strip does.
    private var expandedRows: some View {
        // With no name to show on any row, the column would be an empty gap that chips slid under (#9011).
        let named = filters.contains { !$0.name.isEmpty && $0.options.first?.name != $0.name }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(filters) { filter in
                HStack(spacing: 8) {
                    if named, !filter.name.isEmpty {
                        // A source whose "all" choice is named after the filter itself (玩偶's 全部剧情)
                        // already says it on the first chip; the row label would read it twice (#8550).
                        // The frame stays, so the rows' chips keep one left edge.
                        Text(filter.options.first?.name == filter.name ? "" : filter.name)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.75).frame(width: 56, alignment: .leading)
                    }
                    ChipRow(scrollTo: value(filter)) {
                        GlassGroup(spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(filter.options, id: \.value) { option in
                                    Chip(title: option.name, selected: value(filter) == option.value) { pick(filter, option.value) }
                                        .id(option.value)
                                }
                            }
                        }.padding(.vertical, 4)
                    }
                    if filter.isSearchable {
                        // 400 chips sideways are no easier to search than 400 menu rows (#11007, item 5).
                        Button { searching = filter } label: {
                            Image(systemName: "magnifyingglass").frame(width: 38, height: 38)
                                .glassSurface(.regular, in: Circle())
                        }
                        .accessibilityLabel(L10n.text("Search %@", filter.name))
                        .accessibilityIdentifier("site.filter.\(filter.key).search")
                    }
                }
                .accessibilityIdentifier("site.filter.\(filter.key)")
            }
            if let offeredLast {
                Button { choose(offeredLast) } label: {
                    Label(L10n.text("Last Filters"), systemImage: "clock.arrow.circlepath").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("site.filters.last")
            }
            if anyChanged {
                Button(action: reset) {
                    Label(L10n.text("Reset Filters"), systemImage: "xmark").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityIdentifier("site.filters.reset")
            }
        }
        .tint(.primary)
        .accessibilityIdentifier("site.filters")
        .onChange(of: memoryKey, initial: true) { loadLast() }
        .sheet(item: $searching) { filter in
            CategoryFilterSearchSheet(filter: filter, selected: value(filter)) { pick(filter, $0) }
        }
    }
    #endif

    #if os(macOS)
    /// The filter's choices as Discover's filter popovers lay them out; a long list (years) scrolls, and
    /// a searchable one (#11007, item 5) carries a search box over the grid.
    private func panel(_ filter: CategoryFilter) -> some View {
        CategoryFilterPanel(filter: filter, selected: value(filter)) { option in
            pick(filter, option)
            open = nil
        }
    }
    #else
    private func picker(_ filter: CategoryFilter) -> some View {
        Picker(filter.name, selection: Binding(get: { value(filter) }, set: { pick(filter, $0) })) {
            ForEach(filter.options, id: \.value) { Text($0.name).tag($0.value) }
        }
    }
    #endif
}

#if os(iOS)
/// A long filter's choices as a searchable list (#11007, item 5): typing narrows the 400 names to the
/// ones containing the text, and tapping one picks it through the same `pick` the menus use. Apple TV
/// keeps its focus menu instead: typing a name with the remote costs more than scrolling to it, and a
/// sheet over a pushed page is what the TV pages avoid.
private struct CategoryFilterSearchSheet: View {
    let filter: CategoryFilter
    let selected: String
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(filter.matchingOptions(query: query), id: \.value) { option in
                    Button {
                        pick(option.value)
                        dismiss()
                    } label: {
                        HStack {
                            Text(option.name).foregroundStyle(.primary)
                            Spacer()
                            if option.value == selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.contentShape(Rectangle())
                    }
                }
                if filter.matchingOptions(query: query).isEmpty {
                    Text(L10n.text("No Matching Options")).foregroundStyle(.secondary)
                }
            }
            .textSearchable($query, prompt: L10n.text("Search %@", filter.name))
            .navigationTitle(filter.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("site.filter.\(filter.key).searchSheet")
    }
}
#endif

#if os(macOS)
/// The Mac filter popover's contents: the choices in a grid, a long list scrolling, and past the
/// searchable line (#11007, item 5) a search box over the grid narrowing it as the viewer types.
private struct CategoryFilterPanel: View {
    let filter: CategoryFilter
    let selected: String
    let pick: (String) -> Void
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if filter.isSearchable {
                TextField(L10n.text("Search %@", filter.name), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("site.filter.\(filter.key).search")
            }
            if filter.matchingOptions(query: query).isEmpty {
                Text(L10n.text("No Matching Options")).foregroundStyle(.secondary)
            } else if filter.options.count > CategoryFilter.searchableOptionCount {
                ScrollView { grid }.frame(height: 340)
            } else {
                grid
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(filter.matchingOptions(query: query), id: \.value) { option in
                FilterChoiceButton(title: option.name, selected: selected == option.value) { pick(option.value) }
            }
        }
    }
}
#endif

/// Where a listed title opens: its details, for a drive source's folder the folder's listing, and for a plugin
/// setting listed among titles (`Video.action`) that setting.
struct CatalogDestination: View {
    let video: Video
    let client: CatalogClient
    var body: some View {
        if let action = video.action { PluginActionPage(video: video, client: client, action: action) }
        else if video.isFolder { SiteView(site: client.site, origin: client.origin, jarURL: client.jarURL, folder: video) }
        else { VideoDetailView(video: video, client: client) }
    }
}

/// A plugin setting listed among a source's titles (aowu's 配置中心, FTY's 我的云盘┃配置). It runs in the plugin, as
/// in TVBox; the window the plugin opens for it is drawn here (`PluginScreen`), and the viewer's taps and typing go
/// back to the plugin's own code.
struct PluginActionPage: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let video: Video
    let client: CatalogClient
    let action: String
    private enum Phase: Equatable { case running, showing, finished(String?), failed(String) }
    @State private var phase = Phase.running
    @State private var screen = PluginScreen()
    /// What the viewer typed, by field, until it goes to the plugin with the next tap.
    @State private var typed: [Int: String] = [:]
    @State private var sending = false
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            switch phase {
            case .running:
                ProgressView().padding(.vertical, 80).frame(maxWidth: .infinity)
            case .showing:
                if let window = screen.windows.last {
                    PluginWindowView(window: window, typed: $typed, layers: screen.windows.count, send: send)
                        .id(window.id)
                        .disabled(sending)
                }
            case .finished(let message):
                // Back is focusable, so the remote has somewhere to land on Apple TV.
                EmptyResults(symbol: message == nil ? "checkmark.circle" : "info.circle", title: video.displayName,
                             message: message ?? L10n.text("The plugin finished without a message."),
                             action: L10n.text("Back"), actionSymbol: "chevron.backward") { dismiss() }
                // Each tap runs the setting once more, as a tap on its row does in TVBox: settings that ask for a
                // double tap to confirm (a reset) take two quick taps here. Never disabled, so the second tap counts.
                Button { runAgain() } label: { Label(L10n.text("Run Again"), systemImage: "hand.tap").padding(.horizontal, 8) }
                    .controlButton()
                    .accessibilityIdentifier("pluginSetting.runAgain")
            case .failed(let message):
                EmptyResults(symbol: "exclamationmark.triangle", title: video.displayName, message: message,
                             action: L10n.text("Try Again")) { Task { await run() } }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .glassPanel(cornerRadius: 22)
                    .padding(.bottom, 24).padding(.horizontal, 24)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: notice)
        .navigationTitle(video.displayName)
        .task { await run() }
        .task(id: phase == .showing) {
            // Plugins change their windows on their own (a QR code arriving, a sign-in confirmed): look again.
            guard phase == .showing else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, !sending, let window = screen.windows.last else { continue }
                await deliver(PluginEvent(window: window.id, kind: .poll), quietly: true)
            }
        }
        .onDisappear {
            noticeTask?.cancel()
            guard let window = screen.windows.last else { return }
            let client = client
            Task { _ = try? await client.pluginWindow(PluginEvent(window: window.id, kind: .closeAll)) }
        }
    }

    private func run() async {
        phase = .running
        typed = [:]
        do { show(try await client.runAction(action), first: true) }
        catch is CancellationError { }
        catch { phase = .failed(error.localizedDescription) }
    }

    private func runAgain() {
        Task {
            do { show(try await client.runAction(action), first: true) }
            catch is CancellationError { }
            catch { phase = .failed(error.localizedDescription) }
        }
    }

    /// A page the plugin opens. A sign-in page that only works in its service's app (Bilibili's confirmation page)
    /// goes there when the app is on this device; anything else, or no app, opens as it is.
    private func open(_ link: URL) {
        #if os(iOS)
        let tries = (DriveAppLink.app(opening: link)?.urls ?? []) + [link]
        #else
        let tries = [link]
        #endif
        func attempt(_ index: Int) {
            guard index < tries.count else { return }
            openURL(tries[index]) { opened in if !opened { attempt(index + 1) } }
        }
        attempt(0)
    }

    #if DEBUG
    private static func find(_ text: String, in node: PluginNode) -> PluginNode? {
        if node.tappable, node.spokenText.contains(text) { return node.children.lazy.compactMap { find(text, in: $0) }.first ?? node }
        return node.children.lazy.compactMap { find(text, in: $0) }.first
    }
    #endif

    private func send(_ event: PluginEvent) {
        var event = event
        // Typed text reaches the plugin's fields before the tap runs, as on Android.
        for (field, text) in typed where event.values[field] == nil { event.values[field] = .text(text) }
        Task { await deliver(event, quietly: false) }
    }

    private func deliver(_ event: PluginEvent, quietly: Bool) async {
        if !quietly { sending = true }
        defer { if !quietly { sending = false } }
        do { show(try await client.pluginWindow(event), first: false) }
        catch is CancellationError { }
        catch { if !quietly { phase = .failed(error.localizedDescription) } }
    }

    private func show(_ next: PluginScreen, first: Bool) {
        if screen.windows.last?.id != next.windows.last?.id { typed = [:] }
        screen = next
        for link in next.links { open(link) }
        var said = next.notices.joined(separator: "\n")
        if let copied = next.clipboard {
            // What the plugin copied goes on the pasteboard (Apple TV has none, so it is shown instead).
            #if os(iOS)
            UIPasteboard.general.string = copied
            if said.isEmpty { said = L10n.text("Copied to the clipboard.") }
            #elseif os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copied, forType: .string)
            if said.isEmpty { said = L10n.text("Copied to the clipboard.") }
            #else
            said = said.isEmpty ? copied : said + "\n" + copied
            #endif
        }
        if next.windows.isEmpty {
            // The setting is done: what it said stays on the page; with nothing to say the page goes.
            let failure = next.error.map { L10n.text("The plugin stopped with an error: %@", $0) }
            let message = [first ? next.message : nil, said.isEmpty ? nil : said, failure].compactMap { $0 }.joined(separator: "\n")
            if message.isEmpty && !first { dismiss() } else { phase = .finished(message.isEmpty ? nil : message) }
            return
        }
        phase = .showing
        #if DEBUG
        // `-qaPluginTap <text>` taps the first view showing that text in the plugin's first window, for screenshots.
        if first, let wanted = UserDefaults.standard.string(forKey: "qaPluginTap"), let window = next.windows.last,
           let target = window.root.flatMap({ Self.find(wanted, in: $0) }) {
            Task { try? await Task.sleep(for: .seconds(1)); send(PluginEvent(window: window.id, kind: .click, view: target.id)) }
        }
        #endif
        guard !said.isEmpty else { return }
        notice = said
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notice = nil }
        }
    }
}

/// A QR code in a plugin window (a sign-in page, TVBox's "remote input" page) can't be scanned by the device showing
/// it, so its link opens here. A page the plugin serves from this device (its network address) opens in the app, which
/// has to keep running to answer it; other links open as links do. Apple TV has no browser: its codes are scanned.
private struct PluginCodeLink: View {
    let image: Data
    @Binding var link: URL?
    let open: (URL) -> Void

    var body: some View {
        #if os(tvOS)
        EmptyView()
        #else
        Group {
            if let link {
                Button { open(link) } label: { Label(L10n.text("Open Link"), systemImage: "link").padding(.horizontal, 8) }
                    .controlButton()
                    .accessibilityIdentifier("pluginSetting.openCode")
            }
        }
        .task(id: image) { link = await Self.decode(image) }
        #endif
    }

    /// The web address a QR code in the picture holds, if any.
    nonisolated static func decode(_ data: Data) async -> URL? {
        guard let picture = CIImage(data: data),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        else { return nil }
        for case let code as CIQRCodeFeature in detector.features(in: picture) {
            guard let text = code.messageString?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: text),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            return url
        }
        return nil
    }
}

/// One plugin window, drawn from the plugin's own views. When the plugin paints its window (most do: white
/// cards), its colors are kept on that surface; a plain Android alert takes the app's look instead.
private struct PluginWindowView: View {
    let window: PluginWindow
    @Binding var typed: [Int: String]
    /// Windows open, this one included: under another one, Back returns to it.
    let layers: Int
    let send: (PluginEvent) -> Void
    #if os(tvOS)
    static let scale = 1.7
    private let width: CGFloat = 1100
    #else
    static let scale = 1.0
    private let width: CGFloat = 620
    #endif

    var body: some View {
        let painted = window.surface.map { $0.alpha > 0.5 } ?? false
        VStack(alignment: .leading, spacing: 14 * Self.scale) {
            if layers > 1 {
                Button { send(PluginEvent(window: window.id, kind: .back)) } label: {
                    Label(L10n.text("Back"), systemImage: "chevron.backward")
                }
                .buttonStyle(.bordered)
            }
            if let title = window.title { Text(title).font(.headline) }
            if let message = window.message { Text(message).font(.body).fixedSize(horizontal: false, vertical: true) }
            if let header = window.header { PluginNodeView(node: header, context: context(painted)) }
            if let root = window.root { PluginNodeView(node: root, context: context(painted)) }
            if !window.items.isEmpty { items }
            if let progress = window.progress { PluginNodeView(node: progress, context: context(painted)) }
            if !window.buttons.isEmpty { buttons }
        }
        .padding(painted ? 0 : 20 * Self.scale)
        .frame(maxWidth: width, alignment: .leading)
        .background {
            if let surface = window.surface, painted {
                RoundedRectangle(cornerRadius: 18 * Self.scale, style: .continuous).fill(surface.color)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18 * Self.scale, style: .continuous))
        .environment(\.colorScheme, painted ? ((window.surface?.luminance ?? 0) > 0.5 ? .light : .dark) : colorSchemeFallback)
        .padding(20)
        .frame(maxWidth: .infinity)
    }

    @Environment(\.colorScheme) private var colorSchemeFallback

    private func context(_ painted: Bool) -> PluginNodeView.Context {
        PluginNodeView.Context(window: window.id, painted: painted, typed: $typed, send: send)
    }

    private var items: some View {
        VStack(spacing: 8) {
            ForEach(Array(window.items.enumerated()), id: \.offset) { index, item in
                Button { send(PluginEvent(window: window.id, kind: .item, index: index)) } label: {
                    HStack {
                        Text(item.text).frame(maxWidth: .infinity, alignment: .leading)
                        if window.choice == .multi {
                            Image(systemName: item.checked == true ? "checkmark.square.fill" : "square").foregroundStyle(.tint)
                        } else if item.checked == true {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PluginTapStyle())
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            ForEach(window.buttons.sorted { order($0.role) < order($1.role) }) { button in
                if button.role == .positive {
                    Button(button.text) { send(PluginEvent(window: window.id, kind: .click, view: button.id)) }
                        .prominentButton().disabled(!button.enabled)
                } else {
                    Button(button.text) { send(PluginEvent(window: window.id, kind: .click, view: button.id)) }
                        .buttonStyle(.bordered).disabled(!button.enabled)
                }
            }
        }
    }

    /// Android's order: neutral first, then negative, positive last.
    private func order(_ role: PluginWindow.Button.Role) -> Int {
        switch role { case .neutral: 0; case .negative: 1; case .positive: 2 }
    }
}

private struct PluginNodeView: View {
    struct Context {
        let window: Int
        /// The window has the plugin's own background, so its colors are kept.
        let painted: Bool
        let typed: Binding<[Int: String]>
        let send: (PluginEvent) -> Void
        func tap(_ node: PluginNode) { send(PluginEvent(window: window, kind: .click, view: node.id)) }
        func change(_ node: PluginNode, _ value: PluginEvent.Value) { send(PluginEvent(window: window, kind: .change, values: [node.id: value])) }
    }
    let node: PluginNode
    let context: Context
    /// The address a QR-code picture carries, decoded by `PluginCodeLink`; tapping the picture opens it too.
    @State private var codeLink: URL?
    @State private var showsConfigPage = false
    @Environment(\.openURL) private var openURL
    private var scale: Double { PluginWindowView.scale }

    var body: some View {
        content
            .opacity(node.enabled ? (node.alpha ?? 1) : 0.45)
            #if os(iOS) || os(macOS)
            .sheet(isPresented: $showsConfigPage) {
                if let codeLink { ConfigCenterView { ConfigCenter.local(codeLink) ?? codeLink } }
            }
            #endif
    }

    /// A QR code's link opens in the app when it points at this device's config center; other links open as links do.
    private func openCodeLink(_ url: URL) {
        #if os(iOS) || os(macOS)
        if ConfigCenter.local(url) != nil { showsConfigPage = true; return }
        #endif
        openURL(url)
    }

    @ViewBuilder private var content: some View {
        switch node.kind {
        case .stack, .scroll, .radios: tappable(container)
        case .text: tappable(label(node))
        case .button:
            Button { context.tap(node) } label: { label(node).frame(maxWidth: node.fillWidth ? .infinity : nil) }
                .buttonStyle(.bordered).disabled(!node.enabled)
        case .input: field
        case .check, .switch:
            Toggle(isOn: Binding(get: { node.checked }, set: { context.change(node, .on($0)) })) { label(node) }.settingsSwitch()
                .disabled(!node.enabled)
        case .radio:
            Button { if !node.checked { context.change(node, .on(true)) } } label: {
                HStack(spacing: 10) {
                    Image(systemName: node.checked ? "largecircle.fill.circle" : "circle").foregroundStyle(.tint)
                    label(node)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PluginTapStyle())
        case .progress:
            if node.indeterminate { ProgressView().frame(maxWidth: .infinity) }
            else { ProgressView(value: Double(node.progress - node.minimum), total: Double(max(1, node.maximum - node.minimum))) }
        case .slider: slider
        case .image:
            #if os(iOS) || os(macOS)
            if !node.touch, let codeLink, ConfigCenter.local(codeLink) != nil {
                // Tapping the QR code itself opens the config center this device serves.
                Button { openCodeLink(codeLink) } label: { picture }.buttonStyle(.plain)
            } else {
                tappable(picture)
            }
            #else
            tappable(picture)
            #endif
        case .view: spacer
        }
    }

    // Containers: Android's LinearLayout and FrameLayout, each child with its share of the line.
    @ViewBuilder private var container: some View {
        let spacing = 8 * scale
        switch node.axis {
        case .h:
            let row = HStack(alignment: .center, spacing: spacing) { children }
            if node.kind == .scroll { ScrollView(.horizontal, showsIndicators: false) { row } }
            else { ViewThatFits(in: .horizontal) { row; ScrollView(.horizontal, showsIndicators: false) { row } } }
        case .z:
            ZStack(alignment: .topLeading) { children }
        case .v:
            VStack(alignment: node.centered ? .center : .leading, spacing: spacing) { children }
        }
    }

    @ViewBuilder private var children: some View {
        ForEach(node.children) { child in
            let view = PluginNodeView(node: child, context: context)
            if node.axis == .h, child.weight != nil { view.frame(maxWidth: .infinity, alignment: child.trailing ? .trailing : .leading) }
            else if node.axis == .v, child.fillWidth { view.frame(maxWidth: .infinity, alignment: child.centered ? .center : child.trailing ? .trailing : .leading) }
            else { view }
        }
    }

    /// A view with a listener is a button; one the plugin paints gets its color and rounded plate.
    @ViewBuilder private func tappable(_ inner: some View) -> some View {
        let plated = inner
            .padding(insets)
            .background { if let plate { RoundedRectangle(cornerRadius: 10 * scale, style: .continuous).fill(plate) } }
        if node.tappable {
            Button { context.tap(node) } label: { plated.contentShape(Rectangle()) }
                .buttonStyle(PluginTapStyle())
                .disabled(!node.enabled)
                .accessibilityLabel(node.spokenText)
        } else {
            plated
        }
    }

    /// The plugin's own padding; a painted plate without one still gets room around its content.
    private var insets: EdgeInsets {
        if let p = node.padding { return EdgeInsets(top: p[1] * scale, leading: p[0] * scale, bottom: p[3] * scale, trailing: p[2] * scale) }
        let room = plate == nil ? 0 : 10 * scale
        return EdgeInsets(top: room, leading: room, bottom: room, trailing: room)
    }

    private var plate: Color? {
        guard let background = node.background, background.alpha > 0.05 else { return nil }
        if context.painted { return background.color }
        return node.selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.15)
    }

    private func label(_ node: PluginNode) -> some View {
        Text(node.text ?? "")
            .font(.system(size: (node.size ?? 15) * scale, weight: node.bold ? .semibold : .regular))
            .foregroundStyle(textColor(node))
            .lineLimit(node.lines)
            .multilineTextAlignment(node.centered ? .center : node.trailing ? .trailing : .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func textColor(_ node: PluginNode) -> Color {
        guard context.painted, let color = node.color else { return node.selected ? .accentColor : .primary }
        return color.color
    }

    @ViewBuilder private var field: some View {
        let text = Binding(get: { context.typed.wrappedValue[node.id] ?? node.text ?? "" },
                           set: { context.typed.wrappedValue[node.id] = $0 })
        let prompt = Text(node.hint ?? "")
        Group {
            if node.secure { SecureField(node.hint ?? "", text: text, prompt: prompt) }
            else if node.multiline { TextField(node.hint ?? "", text: text, prompt: prompt, axis: .vertical).lineLimit(3...8) }
            else { TextField(node.hint ?? "", text: text, prompt: prompt) }
        }
        #if !os(tvOS)
        .textFieldStyle(.roundedBorder)
        #endif
        #if os(iOS)
        .keyboardType(node.keyboard == "number" ? .numberPad : node.keyboard == "url" ? .URL : node.keyboard == "email" ? .emailAddress : .default)
        .textInputAutocapitalization(.never)
        #endif
        .autocorrectionDisabled()
        .onSubmit { context.send(PluginEvent(window: context.window, kind: .submit, view: node.id, values: [node.id: .text(text.wrappedValue)])) }
        .disabled(!node.enabled)
    }

    @ViewBuilder private var slider: some View {
        #if os(tvOS)
        HStack(spacing: 20) {
            Button { context.change(node, .number(max(node.minimum, node.progress - node.step))) } label: { Image(systemName: "minus") }
            Text("\(node.progress)").monospacedDigit().frame(minWidth: 80)
            Button { context.change(node, .number(min(node.maximum, node.progress + node.step))) } label: { Image(systemName: "plus") }
        }
        #else
        PluginSlider(node: node) { context.change(node, .number($0)) }
        #endif
    }

    @ViewBuilder private var picture: some View {
        if let data = node.image, let image = PlatformImage(data: data) {
            let width = (node.width ?? Double(image.size.width) / 2) * scale, height = (node.height ?? Double(image.size.height) / 2) * scale
            #if os(macOS)
            let drawn = Image(nsImage: image)
            #else
            let drawn = Image(uiImage: image)
            #endif
            // Plugins' pictures are mostly QR codes: keep their pixels sharp.
            VStack(spacing: 10 * scale) {
                drawn.resizable().interpolation(.none)
                    .aspectRatio(contentMode: node.fill ? .fill : .fit)
                    .overlay { touchArea }
                    .frame(maxWidth: width, maxHeight: height)
                    .clipped()
                if !node.touch { PluginCodeLink(image: data, link: $codeLink, open: openCodeLink) }
            }
            .frame(maxWidth: .infinity)
        } else {
            spacer
        }
    }

    /// On a picture the plugin reads touches on (a color wheel), a tap or the end of a drag sends where it landed.
    @ViewBuilder private var touchArea: some View {
        #if os(tvOS)
        EmptyView()
        #else
        if node.touch, node.enabled {
            GeometryReader { frame in
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { drag in
                        guard frame.size.width > 0, frame.size.height > 0 else { return }
                        context.send(PluginEvent(window: context.window, kind: .touch, view: node.id,
                                                 x: drag.location.x / frame.size.width, y: drag.location.y / frame.size.height))
                    })
            }
        }
        #endif
    }

    /// An empty view: a gap, or a line or block when the plugin colors it.
    @ViewBuilder private var spacer: some View {
        if let plate, let height = node.height {
            Rectangle().fill(plate).frame(height: CGFloat(height * scale))
                .frame(maxWidth: node.fillWidth ? .infinity : node.width.map { CGFloat($0 * scale) } ?? .infinity)
        } else if node.weight != nil {
            Spacer(minLength: 0)
        } else if let height = node.height {
            Color.clear.frame(height: CGFloat(height * scale))
        }
    }
}

#if !os(tvOS)
/// A plugin's SeekBar: the plugin hears the value once the drag ends, as Android's onStopTrackingTouch.
private struct PluginSlider: View {
    let node: PluginNode
    let commit: (Int) -> Void
    @State private var value: Double?
    var body: some View {
        HStack {
            Slider(value: Binding(get: { value ?? Double(node.progress) }, set: { value = $0 }),
                   in: Double(node.minimum)...Double(max(node.minimum + 1, node.maximum)), step: Double(node.step)) { editing in
                if !editing, let value { commit(Int(value)); self.value = nil }
            }
            Text("\(Int(value ?? Double(node.progress)))").monospacedDigit().frame(minWidth: 40)
        }
    }
}
#endif

/// Taps on a plugin's own rows: no extra chrome (the plugin paints them), a lift on Apple TV focus.
private struct PluginTapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        PluginFocusLift(label: configuration.label, pressed: configuration.isPressed)
        #else
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        #endif
    }
}

#if os(tvOS)
private struct PluginFocusLift<Label: View>: View {
    @Environment(\.isFocused) private var focused
    let label: Label
    let pressed: Bool
    var body: some View {
        label
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accentColor, lineWidth: focused ? 4 : 0) }
            .scaleEffect(pressed ? 0.98 : focused ? 1.03 : 1)
            .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 12, y: 6)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}
#endif

/// The details the last few pushed video pages loaded, by the page (`Route`) that showed them. A page that SwiftUI
/// builds again for the same place on its stack finds them here (`VideoDetailView.loadDetail`); a page pushed anew
/// is another route and loads afresh. Memory only, and only the last few.
@MainActor final class LoadedDetails {
    static let shared = LoadedDetails()
    private static let limit = 6
    private var entries: [(page: UUID, id: String, video: Video)] = []
    func video(page: UUID, id: String) -> Video? { entries.last { $0.page == page && $0.id == id }?.video }
    func keep(_ video: Video, page: UUID, id: String) {
        entries.removeAll { $0.page == page && $0.id == id }
        entries.append((page, id, video))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }
}

private extension PluginColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}

#if os(macOS)
private typealias PlatformImage = NSImage
#else
private typealias PlatformImage = UIImage
#endif

struct VideoDetailView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.swapRoute) private var swapRoute
    @Environment(\.routePage) private var routePage
    let video: Video
    let client: CatalogClient
    /// Opened from Continue Watching: on an iPhone the page resumes it at once.
    var resume: PlaybackHistoryEntry? = nil
    /// Show Details from history waits for a deliberate Play, regardless of the global auto-play settings.
    var allowsAutomaticPlayback = true
    /// Discover's title page shows only the episodes, in its own rows (`embedded`).
    var embed: DetailEmbed? = nil
    /// Discover's title page: the details failed to load, so the page may try the next match (#2366).
    var onDetailFailed: (() -> Void)? = nil
    #if !os(tvOS)
    /// The episode row's All sheet.
    @State private var showsAllEpisodes = false
    /// Only the expanded episode sheets, not the layout of the watch page itself (#2071).
    @StoredSetting(EpisodeSheetLayoutButton.key, store: Profiles.shared.currentDefaults) private var sheetListOnly = false
    /// The page of a long series the All sheet shows (#1464); nil for the one with the episode being watched.
    @State private var episodePage: Int?
    #endif
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var fullScreen = false
    /// Full Screen came from turning the phone sideways, so turning it upright again returns to the page.
    @State private var turnedFullScreen = false
    /// The page's player shows its picture (or an error); until then the page's cover stays over it.
    @State private var playerStarted = false
    /// The page's player, whose wait the cover tells about.
    @State private var playerSession: PlaybackSession?
    /// Settings › Playback: a video started on its page goes Full Screen at once (#1065).
    @StoredSetting(WatchPage.fullScreenKey) private var startsFullScreen = false
    /// The viewer can choose before the source has even found a link (#5015). That choice takes precedence
    /// over Start in Full Screen for this start only.
    private enum StartScreen { case fullScreenWhenReady, fullScreen, inline }
    @State private var startScreen: StartScreen?
    /// iPad: the page's room, inside the safe area (`padPage`).
    @State private var padSize = CGSize.zero
    #endif
    #if os(iOS) || os(macOS)
    /// The source's config center, open in the app (`ConfigCenterView`).
    @State private var showsConfigCenter = false
    #endif
    /// Settings › Playback: a video of one episode plays as its page opens (#885), a series too with Play Series
    /// Automatically (#6535); on the Mac and Apple TV as well, off unless turned on there (#6671).
    @StoredSetting(PageAutoPlay.key) private var autoPlays = PageAutoPlay.standard
    @StoredSetting(PageAutoPlay.seriesKey) private var autoPlaysSeries = PageAutoPlay.seriesStandard
    /// Play Automatically opened this page's video in the player already (iPad, the Mac, Apple TV): coming back to the
    /// page doesn't start it again.
    @State private var autoPlayed = false
    /// The watch page already resumed its Continue Watching entry on first appearing (iPhone): coming back to it
    /// resumes again only with Play Automatically on (#8137).
    @State private var resumed = false
    @State private var requestTask: Task<Void, Never>?
    @State private var detail: Video?
    /// Short labels (第1集) for lines whose episode names are file names, by episode id (#318). Display only.
    @State private var episodeLabels: [Episode.ID: String] = [:]
    /// Resolution and size read from file names (4K · 5.2G, #620), or their media badges, under the episodes' names.
    @State private var episodeDetails: [Episode.ID: EpisodeFileInfo.Detail] = [:]
    /// What each line's names say (4K, Dolby Vision), summed up under the title (#2542).
    @State private var lineTags: [String: MediaTags] = [:]
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    /// Settings › Playback: leave the fast lines (极速/流畅…) out of the line picker (#4447).
    @StoredSetting(PlaybackLineFilter.hideFastKey) private var appHidesFastLines = false
    /// The line the optional preference picked on this visit; a plug-in may still need its own sign-in (#1707).
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(PreferredCloudLine.orderKey) private var preferredCloudOrder = ""
    @State private var preferenceChosenFlag: String?
    @State private var preferenceNeedsManualPlay = false
    @State private var error: String?
    @State private var busy = false
    @State private var pendingPlan: PlaybackPlan?
    @State private var pendingEpisode: Episode?
    /// The season title `pendingEpisode` belongs to when it came from the merged seasons list; nil for this page's own.
    @State private var pendingVideo: Video?
    @State private var choosingQuality = false
    #if !os(tvOS)
    /// Change Source's list over the page (`changeSource`), and what was chosen in it, done once the list has gone.
    @State private var changingSource = false
    @State private var sourceChoice: SourceChoice?
    private enum SourceChoice { case source(SourceTitleMatch.Candidate), searchAll }
    #endif
    @State private var synopsisExpanded = false
    /// The title and synopsis in the app's language, when Translate under the synopsis was tapped (#6673).
    @State private var translation = DetailTranslation()
    @State private var selectedFlag: String?
    /// 倒序: the episode lists show the last episode first. Remembered for every video.
    @AppStorage("episodesReversed") private var reversesEpisodes = false
    @AppStorage("episodesExpanded") private var expandsEpisodes = false
    #if !os(tvOS)
    @State private var episodesTop = PagePlace()
    #endif
    /// 选集封面: the episodes as picture tiles even when TMDB has no still for them, the source's own cover
    /// standing in, else the episode number on a plate. Off, a source TMDB doesn't know keeps its small cards.
    @AppStorage("episodesShowCovers") private var showsEpisodeCovers = false
    /// 文件名: the episode tiles lead with the source's file name rather than TMDB's title (#1981). Remembered for
    /// every video, like 倒序; the tiles read it themselves.
    @AppStorage(EpisodeTitleStyle.key) private var episodeTitleStyle = EpisodeTitleStyle.summary.rawValue
    /// 短剧模式: small chips instead of picture tiles, only once the viewer picks it.
    private var showsCompactEpisodes: Bool { EpisodeTitleStyle.normalized(episodeTitleStyle) == .compact }
    private func cycleEpisodeStyle() {
        episodeTitleStyle = EpisodeTitleStyle.normalized(episodeTitleStyle).toggled.rawValue
    }
    private var episodeStyleSymbol: String {
        switch EpisodeTitleStyle.normalized(episodeTitleStyle) {
        case .summary: "doc.text"
        case .fileName: "doc.text.fill"
        case .compact: "square.grid.3x3.fill"
        }
    }
    private var episodeStyleLabel: String {
        switch EpisodeTitleStyle.normalized(episodeTitleStyle) {
        case .summary, .fileName: "File Names"
        case .compact: "Compact Episodes"
        }
    }
    /// The video whose cover stands in on those tiles: the card the page opened from, else its details.
    private var episodeCoverPoster: Video { video.poster != nil ? video : detail ?? video }
    /// Play takes over focus from the loading placeholder; otherwise nothing is focused once details load.
    @FocusState private var playFocused: Bool
    /// This page's claim on Discover's headline Play, so a page leaving cannot withdraw its successor's.
    @State private var embedPlayOwner = UUID()
    #if os(iOS)
    /// This page hid the music strip (#10490), so leaving it brings the strip back exactly once.
    @State private var hidMusicStrip = false
    #endif
    #if os(tvOS)
    /// Apple TV's page: scrolled past the hero (the backdrop frosts), the hero's other buttons, the full synopsis.
    @State private var tvScrolled = false
    @FocusState private var tvHeroFocus: TVHeroItem?
    @State private var showsTVSynopsis = false
    #endif
    #if os(macOS)
    /// Scrolled past the hero, so the toolbar shows the title the hero showed.
    @State private var macPastHero = false
    #endif
    @State private var containerWidth: CGFloat = 0
    /// The cover's width over height once it loads; landscape covers are common (Bilibili, short dramas).
    @State private var artAspect: CGFloat?
    /// TMDB's backdrop once its picture has loaded. The source's cover stays until then, and when it never does
    /// (image.tmdb.org is blocked on some networks, #237).
    @State private var loadedBackdrop: URL?
    /// The episode whose playback is being prepared; its row and the Play button show progress.
    @State private var loadingEpisode: Episode.ID?
    /// A failed or blocked playback attempt, shown as an inline banner beside the artwork.
    @State private var playbackIssue: PlaybackIssue?
    /// The sign-in the banner last offered, kept while a retry runs (the banner itself clears, #6369): the same
    /// episode failing again in words that no longer name the drive keeps its sign-in button.
    @State private var offeredSignIn: PlaybackIssue?
    /// A drive sign-in the source's CatPawOpen bundle runs itself, with its own code (`CatPawSignIn`).
    @State private var bundleSignIn: BundleSignIn?
    /// The app's own sign-in for a drive whose login expired, offered from the playback banner (#3514).
    @State private var ownDriveSignIn: CloudProvider?
    @State private var choosingDownloads = false
    /// How many episodes were just queued, shown briefly under the header.
    @State private var queuedNotice: Int?
    /// TMDB's details for the video (TMDBViews.swift). The page shows the source's own until they are in, then fades them in.
    @State private var tmdb = TMDBLookup()
    @State private var sourceDouban: DoubanRating.Match?
    @State private var editingDouban = false
    /// Every line the source lists, in order.
    private var allFlags: [String] {
        var seen = Set<String>()
        return (detail?.episodes ?? []).map(\.flag).filter { seen.insert($0).inserted }
    }
    /// The lines the picker offers: all of them, or only the original-quality ones with Hide Fast Lines on (#4447).
    /// The source's own order and Hide Fast Lines, else the app's (#7563).
    private var lineRule: SourceLineRule {
        store.sourceLines.resolved(for: client, order: PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                                                                         rawOrder: preferredCloudOrder), hideFast: appHidesFastLines)
    }
    private var cloudOrder: [PreferredCloudLine] { lineRule.order }
    private var hideFastLines: Bool { lineRule.hideFast }
    private var flags: [String] { PreferredCloudLine.ordered(PlaybackLineFilter.visible(allFlags, hideFast: hideFastLines), by: cloudOrder) }
    private var activeFlag: String { PlaybackLineFilter.preferredFlag(allFlags, current: selectedFlag, hideFast: hideFastLines) ?? "" }
    /// The active line's episodes. `activeFlag` goes through every episode, so it is read once, not once per episode:
    /// in the filter it made each page update quadratic (4 lines of 1,000 episodes took seconds, and iOS killed the app).
    private var activeEpisodes: [Episode] {
        let flag = activeFlag
        return (detail?.episodes ?? []).filter { $0.flag == flag }
    }
    /// Where Play Automatically presses the page's Play, once per visit: iPad (#1168), whose video then plays in the page,
    /// the Mac and Apple TV (#6671), whose player opens. Not the iPad app on a Mac, whose page stays as the Mac app's.
    private var autoPlayOpensPlayer: Bool {
        #if os(iOS)
        showsPadPage
        #else
        true
        #endif
    }
    /// A list the viewer opened over the page (Change Source, Cache, a quality to pick), so Play Automatically doesn't
    /// start under it.
    private var choosingOverPage: Bool {
        #if os(tvOS)
        choosingDownloads || choosingQuality
        #else
        changingSource || choosingDownloads || choosingQuality
        #endif
    }
    private var wideMinWidth: CGFloat {
        #if os(tvOS)
        1200
        #else
        760
        #endif
    }
    private func startRequest(_ operation: @escaping @MainActor () async -> Void) {
        let previous = requestTask
        previous?.cancel()
        requestTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    var body: some View {
        // The scores' badges open the title's page on their sites (#8751); on Apple TV, without a browser, they stay inert.
        Group { if let embed { embedded(embed) } else { fullPage } }
            #if os(iOS)
            // A video's own page: the music strip gives way while it is up (#10490), as it already does
            // while the video plays. The music plays on, and the strip returns when the page closes.
            // Discover's title page hides it itself, whether this page is embedded there or not.
            .onAppear {
                if embed == nil, !hidMusicStrip { hidMusicStrip = true; store.music.hideStrip() }
            }
            .onDisappear {
                if hidMusicStrip { hidMusicStrip = false; store.music.showStrip() }
            }
            #endif
            .environment(\.ratingLinkContext, ratingLinkContext)
            .modifier(FavoriteTypeKeeper(item: videoFavorite(), category: currentVideo().category, details: tmdb.details))
    }

    private var fullPage: some View {
        Group {
            #if os(iOS)
            // Boxed, as `watchEpisodes` below: unoptimized, each modifier under this Group kept a copy of the whole page's
            // type on the stack (290 KB for this getter alone), and turning the phone (which swaps these two) or opening a
            // title ran a Debug build past the iPhone's 1 MB main-thread stack (12-18; #3849, #4241).
            if watchLayout { AnyView(watchBody) } else if showsPadPage { AnyView(padPage) } else { AnyView(pageBody) }
            #elseif os(tvOS)
            if showsBilibiliTVPage { bilibiliTVPage } else if showsTVLoadingHero { tvLoadingHero } else { tvDetailPage }
            #else
            macPage
            #endif
        }
        // Translate under the synopsis asks the device here, where Translation can ask to download a language (#6673).
        .subtitleTranslation(active: translation.needsSession)
        #if os(iOS) && DEBUG
        // `-qaAllEpisodes 1` opens All once the episodes are in, for the picker's QA (#6279); `-qaAllEpisodes large`
        // opens it at full height, for `-qaAutoScroll`. On iPad, whose source page lists every episode, All comes up
        // over it as Discover's title page shows it there.
        .task(id: activeEpisodes.count) {
            guard activeEpisodes.count > 2, UserDefaults.standard.string(forKey: "qaAllEpisodes") != nil, !Self.qaOpenedAll else { return }
            Self.qaOpenedAll = true
            try? await Task.sleep(for: .seconds(1))
            showsAllEpisodes = true
        }
        .sheet(isPresented: Binding(get: { showsAllEpisodes && !watchLayout }, set: { showsAllEpisodes = $0 })) { allEpisodes }
        #endif
        #if os(macOS)
        // Over the page, not an inset: as an inset the wait changed the scroll view's bottom margin when it started, when
        // its spinner became the card and when it ended, and the page jumped; its bare spinner sat between two rows as if
        // part of the page. Play spins meanwhile; the card comes once the wait has something to say.
        .overlay(alignment: .bottom) { loadingCard }
        #else
        .safeAreaInset(edge: .bottom) { if !isWatchPage && !showsTVLoadingHero { loadingCard } }
        #endif
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        #if os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { DetailAurora(poster: video.poster, headers: video.posterHeaders) }
        // As Apple TV's page: the picture behind the title reads best, and the same, on a dark page.
        .environment(\.colorScheme, .dark)
        #else
        .screenBackdrop()
        #endif
        // Media Badges turned on or off in Settings while this page waits under it.
        .onChange(of: showsMediaBadges) { _, _ in if let episodes = detail?.episodes { Task { await workOutEpisodeInfo(episodes) } } }
        // Apple TV's Bilibili video page sets its title in its hero; a bar over it only repeated it.
        // Apple TV's pages set their title in their hero; a bar over it only repeated it.
        .screenTitle(video.displayName, shown: false)
        #if os(iOS)
        .modifier(PadPageTitle(hidden: showsPadPage))
        #endif
        .task {
            store.searchModel.suspend()
            #if os(iOS)
            // From Continue Watching the watch page resumes at once, resolving its own details. Where the title was
            // left last, not where it was when the page opened: back on the page after Search Other Sources or another
            // tab, the episodes played since then count (#4691). Back on the page, though, it resumes only with Play
            // Automatically on; with it off the cover waits for Play (#8137).
            let continues = watchLayout && watchChannel == nil && store.resumingHistoryID == nil
            if allowsAutomaticPlayback, continues, let resume, PageAutoPlay.resumes(returning: resumed, autoPlays: autoPlays) {
                resumed = true
                store.resume(store.playbackHistory.entries.first { $0.id == resume.id } ?? resume)
            }
            #endif
            if detail == nil { await loadDetail(keptForPage: true) }
            // Play Automatically, once the source has answered with something to play. Not for a page left while its
            // details were still coming (it would play behind the viewer's back), nor under a list the viewer opened
            // meanwhile (Change Source, Cache, a quality): the viewer is choosing, so the page waits for Play.
            let preferenceNeedsPlay = preferenceChosenFlag == activeFlag && preferenceNeedsManualPlay
            let startsByItself = allowsAutomaticPlayback && !Task.isCancelled && !choosingOverPage && !preferenceNeedsPlay
                && PageAutoPlay.starts(episodes: activeEpisodes.count, autoPlays: autoPlays, series: autoPlaysSeries)
            #if os(iOS)
            // A video of one episode then plays by itself, from where the viewer stopped if watched before. One of
            // several waits on its cover for the viewer to choose the line and episode (#260), unless Play Series
            // Automatically is on too (#6535): then it starts at the episode stopped at, or the first.
            // With Play Automatically off it waits on its cover too, for Play (#885).
            if continues, resume == nil, watchChannel == nil, store.resumingHistoryID == nil, startsByItself {
                playWatchCover()
            }
            #endif
            // iPad, the Mac and Apple TV start the episode as Play would (`autoPlayOpensPlayer`),
            // once per visit to the page (#1168, #6671); a series too, with Play Series Automatically (#6535).
            if autoPlayOpensPlayer, startsByItself, !autoPlayed, store.resumingHistoryID == nil, store.playing == nil, let detail,
               let first = PageAutoPlay.episode(history: watchHistory, line: activeEpisodes, all: detail.episodes) {
                autoPlayed = true
                startRequest { await play(first) }
            }
            #if DEBUG
            // `-qaDownloadPicker 1` opens the episode picker, for screenshots.
            if UserDefaults.standard.bool(forKey: "qaDownloadPicker") { choosingDownloads = true }
            #endif
        }
        .onDisappear { requestTask?.cancel() }
        .task(id: detail?.id) { await startTMDB() }
        .task(id: "\(detail?.id ?? "")|\(searchesDouban)") {
            guard let detail else { return }
            let key = doubanKey
            let choice = DoubanRating.chosenSubject(for: key)
            let match = try? await DoubanRating.sourceMatch(detail, listVideo: video, key: key, searches: searchesDouban)
            if !Task.isCancelled, DoubanRating.chosenSubject(for: key) == choice {
                sourceDouban = match
            }
        }
        #if !os(tvOS)
        .sheet(isPresented: $editingDouban) { doubanEditor }
        #endif
        #if !os(tvOS)
        .sheet(isPresented: $changingSource, onDismiss: finishSourceChoice) {
            DetailSourcesSheet(name: currentVideo().name, year: currentVideo().year, site: client.site.key) { match in
                sourceChoice = .source(match)
                changingSource = false
            } searchAll: {
                sourceChoice = .searchAll
                changingSource = false
            }
            .environment(store)
        }
        #endif
        .onChange(of: choosingQuality) { _, open in if !open && !busy { loadingEpisode = nil } }
        #if os(iOS) || os(macOS)
        .sheet(isPresented: $showsConfigCenter, onDismiss: { Task { await store.refreshBundle(of: client.site, page: configCenterAddress()) } }) { ConfigCenterView { await configCenterAddress() } }
        #endif
        // The source's own sign-in where playback failed, then the episode that needed the account plays. Plugins that
        // sign in by themselves show their code while the request runs (PluginSignIn); the app's sign-ins stay in
        // Settings, whose accounts every source gets.
        #if os(tvOS)
        .fullScreenCover(item: $bundleSignIn) { pending in
            CatPawSignInView(client: client, provider: pending.provider) { retryAfterSignIn() }
        }
        #else
        .sheet(item: $bundleSignIn) { pending in
            CatPawSignInView(client: client, provider: pending.provider) { retryAfterSignIn() }
        }
        #endif
        // The app's own sign-in for a drive whose login expired, offered from the playback banner (#3514).
        #if os(tvOS)
        .fullScreenCover(item: $ownDriveSignIn) { drive in
            ownDriveSignInView(drive)
        }
        #else
        .sheet(item: $ownDriveSignIn) { drive in
            ownDriveSignInView(drive)
        }
        #endif
        .downloadPicker(isPresented: $choosingDownloads) {
            DownloadPicker(video: video, site: client.site, flag: activeFlag,
                           episodes: activeEpisodes) { count in
                guard count > 0 else { return }
                withAnimation(.smooth(duration: 0.2)) { queuedNotice = count }
                Task { try? await Task.sleep(for: .seconds(6)); withAnimation(.smooth(duration: 0.2)) { queuedNotice = nil } }
            }
        }
        .overlay { qualityDialog }
        #if !os(tvOS)
        .modifier(DiscoverToastHost(active: embed == nil))
        #endif
        #if DEBUG
        // `-qaAskQuality 1`: the first episode asks which quality to play once the page has loaded (#3068).
        .task(id: detail?.id) {
            guard UserDefaults.standard.bool(forKey: "qaAskQuality"), let episode = activeEpisodes.first else { return }
            try? await Task.sleep(for: .seconds(1))
            startRequest { await play(episode, asking: true) }
        }
        #endif
    }

    /// One page on Mac, iPad and Apple TV: the banner, the synopsis, the episodes, then TMDB's cast and facts. An episode
    /// rail beside the banner (once used for long lists, and always on Apple TV) squeezed the banner into a card.
    private var pageBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if detail != nil {
                    sourceExtras
                    episodePanel
                    sourceRelated
                    tmdbExtras
                } else if let error {
                    errorCard(error).padding(.top, 12)
                } else {
                    // The Play placeholder in the header holds focus while details load.
                    DetailSkeleton()
                }
            }
            .pageContainer()
        }
    }

    /// Apple TV until the details are in (loading, or they failed): the cover across the screen with the title, as the
    /// Bilibili page's hero.
    private var showsTVLoadingHero: Bool {
        #if os(tvOS)
        detail == nil && !showsBilibiliTVPage
        #else
        false
        #endif
    }

    #if os(tvOS)
    /// The Bilibili page's hero while the details load: the title, then skeletons where the facts, Play, the four
    /// actions and the synopsis will be; if they fail, what went wrong with Try Again where Play would be.
    private var tvLoadingHero: some View {
        let subtitle = video.remarks.isEmpty ? video.year ?? "" : video.displayRemarks
        return ZStack(alignment: .bottomLeading) {
            TVCoverBackdrop(url: video.poster, headers: video.posterHeaders, frosted: false)
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(video.displayName).font(.system(size: 64, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                        .frame(maxWidth: 1300, alignment: .leading)
                        .shadow(color: .black.opacity(0.45), radius: 12)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 28, weight: .medium)).lineLimit(1).opacity(0.7)
                    } else if error == nil || busy {
                        SkeletonBlock(cornerRadius: 8).frame(width: 420, height: 30)
                    }
                }
                if let error, !busy {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.text("Unable to load video details")).font(.system(size: 30, weight: .semibold))
                        Text(error).font(.system(size: 24)).lineLimit(2).opacity(0.6).frame(maxWidth: 1100, alignment: .leading)
                    }
                    .padding(.top, 8)
                    HStack(spacing: 18) {
                        Button { startRequest { await loadDetail() } } label: { Label(L10n.text("Try Again"), systemImage: "arrow.clockwise") }
                            .buttonStyle(DiscoverTVActionStyle(height: 82, font: 28))
                            .focused($playFocused)
                            .accessibilityIdentifier("detail.retry")
                        // Neither needs the details that failed: the title can still be saved from the list's
                        // own facts, and another source is what a failed one calls for (#5490, #2434).
                        let saved = store.favorites.contains(videoFavorite())
                        Button { store.favorites.toggle(videoFavorite()) } label: {
                            Label(L10n.text(saved ? "Saved" : "Favorite"), systemImage: saved ? "heart.fill" : "heart")
                        }
                        .buttonStyle(DiscoverTVActionStyle(height: 82, font: 28))
                        .accessibilityIdentifier("detail.favorite")
                        Button { changeSource() } label: { Label(L10n.text("Change Source"), systemImage: "magnifyingglass") }
                            .buttonStyle(DiscoverTVActionStyle(height: 82, font: 28))
                            .accessibilityIdentifier("detail.searchOtherSources")
                        Button { dismiss() } label: { Label(L10n.text("Go back"), systemImage: "chevron.backward") }
                            .buttonStyle(DiscoverTVActionStyle(height: 82, font: 28))
                            .accessibilityIdentifier("detail.goBack")
                    }
                    .padding(.top, 16)
                    .focusSection()
                    // The error can arrive before the page has finished appearing, too early for the focus request in
                    // loadDetail: Try Again takes it once it is on screen.
                    .task(id: error) { try? await Task.sleep(for: .milliseconds(400)); playFocused = true }
                } else {
                    HStack(alignment: .top, spacing: 72) {
                        VStack(alignment: .leading, spacing: 22) {
                            // Holds focus while it loads, so Back leaves the page.
                            SkeletonBlock(cornerRadius: 41).frame(height: 82)
                                .loadingFocus(takeFocus: true) { dismiss() }
                                .accessibilityLabel(L10n.text("Loading video details…"))
                                .accessibilityIdentifier("detail.loading")
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(0..<4, id: \.self) { _ in
                                    VStack(spacing: 12) {
                                        SkeletonBlock(cornerRadius: 24).frame(height: 76)
                                        SkeletonBlock(cornerRadius: 6).frame(width: 64, height: 20)
                                    }
                                }
                            }
                        }
                        .frame(width: 540)
                        VStack(alignment: .leading, spacing: 16) {
                            SkeletonBlock(cornerRadius: 8).frame(height: 28)
                            SkeletonBlock(cornerRadius: 8).frame(height: 28)
                            SkeletonBlock(cornerRadius: 8).frame(width: 560, height: 28)
                        }
                        .frame(maxWidth: 1000, alignment: .leading)
                        .padding(.top, 8)
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.horizontal, 96).padding(.bottom, 140)
        }
        .ignoresSafeArea()
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .transition(.opacity)
        .animation(.smooth(duration: 0.3), value: error)
    }
    #endif

    /// A Bilibili video on Apple TV gets its own page (BilibiliTVVideoPage).
    private var showsBilibiliTVPage: Bool {
        #if os(tvOS)
        client.site.isBilibili && BilibiliAPI.isVideo(video.id)
        #else
        false
        #endif
    }

    private var isWatchPage: Bool {
        #if os(iOS)
        watchLayout || showsPadPage
        #else
        false
        #endif
    }
    /// iPad in landscape: the player and the video's details at the left, episodes and recommendations at the right.
    private var splitsPage: Bool {
        #if os(iOS)
        showsPadPage && padSize.width > padSize.height && padSize.width >= 760
        #else
        false
        #endif
    }

    @ViewBuilder private var loadingCard: some View {
        if busy {
            // Keyed by the step, so the timer restarts when details turn into resolving a link.
            #if os(macOS)
            LoadingCard(maxWidth: LoadingCard.compact, spinsFirst: false) { .source(client.site, origin: client.origin, title: busyTitle) }
                .id(busyTitle)
                .frame(maxWidth: .infinity).padding(.horizontal, Layout.gutter).padding(.bottom, 24)
            #else
            LoadingCard { .source(client.site, origin: client.origin, title: busyTitle) }
                .id(busyTitle)
                .frame(maxWidth: .infinity).padding(.horizontal, Layout.gutter).padding(.bottom, 24)
            #endif
        }
    }
    @ViewBuilder private var playbackBanner: some View {
        if let count = queuedNotice {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Brand.accent)
                Text(count == 1 ? L10n.text("1 episode added to the cache.") : L10n.text("%lld episodes added to the cache.", count)).font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Button(L10n.text("Show Cache")) { store.section = .downloads }.settingsButton()
            }
            .padding(14)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        if let issue = playbackIssue {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: issue.signIn != nil ? "person.crop.circle.badge.exclamationmark.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.amber)
                    .frame(width: 36, height: 36)
                    .background(Brand.amber.opacity(0.15), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.text("Couldn't play %@", EpisodeRow.title(issue.episode.name)))
                            .font(.headline).lineLimit(2)
                        Text(issue.message).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).selectable()
                    }
                    HStack(spacing: 8) {
                        if let provider = issue.signIn {
                            Button(provider == "ucToken" ? L10n.text("Get UC TV Token") : L10n.text("Sign In to %@", CatPawSignIn.driveName(provider))) {
                                bundleSignIn = BundleSignIn(provider: provider)
                            }
                            .settingsButton(prominent: true)
                            .accessibilityIdentifier("playbackIssue.bundleSignIn")
                        }
                        if let drive = issue.ownSignIn {
                            Button(L10n.text("Sign In to %@", drive.name)) { ownDriveSignIn = drive }
                                .settingsButton(prominent: true)
                                .accessibilityIdentifier("playbackIssue.ownDriveSignIn")
                        }
                        Button(L10n.text("Retry")) { startRequest { await play(issue.episode) } }
                            .settingsButton(prominent: issue.signIn == nil)
                        // The resolve failed on this line, and the episode has other lines (#3518):
                        // offer the same episode on the next one, by the same rules automatic line
                        // fallback uses (#2560) — exact name, else episode number, else a single-episode
                        // film. Not for sign-in failures: another line of the same drive needs the same sign-in.
                        if issue.signIn == nil, issue.ownSignIn == nil, let next = nextLineEpisode(after: issue.episode) {
                            Button(L10n.text("Try Another Line")) {
                                preferenceChosenFlag = nil; selectedFlag = next.flag
                                startRequest { await play(next) }
                            }
                            .settingsButton()
                            .accessibilityIdentifier("playbackIssue.tryAnotherLine")
                        }
                        #if os(tvOS)
                        // A focusable action instead of the small corner close button.
                        Button(L10n.text("Dismiss")) { withAnimation(.smooth(duration: 0.2)) { playbackIssue = nil } }.settingsButton()
                        #endif
                    }
                }
                Spacer(minLength: 0)
                #if !os(tvOS)
                Button { withAnimation(.smooth(duration: 0.2)) { playbackIssue = nil } } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.07), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("Dismiss")).help(L10n.text("Dismiss"))
                #endif
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
    private func errorCard(_ error: String) -> some View {
                    let shown = ErrorPresentation.summarize(
                        error,
                        fallback: detail == nil
                            ? L10n.text("Try again, or go back and choose another video.")
                            : L10n.text("Try another episode or playback source.")
                    )
                    return ErrorState(
                        title: detail == nil ? L10n.text("Unable to load video details") : L10n.text("Unable to start playback"),
                        message: shown.message,
                        details: shown.details,
                        retry: detail == nil ? { startRequest { await loadDetail() } } : nil,
                        goBack: { dismiss() },
                        busy: busy,
                        backTitle: L10n.text("Go back")
                    )
    }
    private var busyTitle: String {
        if detail == nil { return L10n.text("Loading video details…") }
        let episode = detail?.episodes.first { $0.id == loadingEpisode }
        return episode.map { L10n.text("Getting the video link for %@…", EpisodeRow.title($0.name)) } ?? L10n.text("Getting the video link…")
    }
    /// The episodes' short labels and their lines (size, badges) and each line's tags. Worked out once, off the main
    /// thread: a line can hold thousands of episodes.
    private func workOutEpisodeInfo(_ episodes: [Episode]) async {
        let badges = showsMediaBadges
        (episodeLabels, episodeDetails, lineTags) = await Task.detached(priority: .userInitiated) {
            let labels = EpisodeLabels.labels(episodes)
            return (labels, EpisodeFileInfo.details(episodes, labels: labels, badges: badges), EpisodeFileInfo.lineTags(episodes))
        }.value
    }
    /// The video's own name and remarks (「4K 杜比视界」) with what the line shown says: the badges under the title.
    private var mediaBadges: [MediaBadge] {
        guard showsMediaBadges else { return [] }
        let video = currentVideo()
        return MediaTags.best([MediaTags(video.name), MediaTags(video.remarks), lineTags[activeFlag] ?? MediaTags()]).badges
    }
    @ViewBuilder private func mediaBadgeRow(size: CGFloat = MediaBadgeMetrics.header) -> some View {
        let badges = mediaBadges
        if !badges.isEmpty {
            MediaBadgeRow(badges: badges, size: size).transition(.opacity).accessibilityIdentifier("detail.mediaBadges")
        }
    }
    /// `keptForPage`: the page was built again on a stack it never left (Apple TV builds a tab's pages again when the
    /// viewer returns to the tab, after Change Source's search say): it shows the details it had at once, instead of
    /// waiting seconds on its backdrop for the source again, behind the searches still finishing (#6512).
    private func loadDetail(keptForPage: Bool = false) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let kept = keptForPage ? routePage.flatMap { LoadedDetails.shared.video(page: $0, id: video.id) } : nil
            #if DEBUG
            // `-qaDetailDelay <seconds>`: holds the details back, to see the page while they load.
            let delay = UserDefaults.standard.double(forKey: "qaDetailDelay")
            if delay > 0, kept == nil { try await Task.sleep(for: .seconds(delay)) }
            #endif
            let value: Video
            let stored = kept == nil && (client.site.type == 3 || client.site.type == 4) ? await client.storedDetail(video.id) : nil
            if let shown = kept ?? stored { value = shown } else { value = try await client.detail(video.id) }
            try Task.checkCancellation()
            await workOutEpisodeInfo(value.episodes)
            detail = value
            if let routePage { LoadedDetails.shared.keep(value, page: routePage, id: video.id) }
            if stored != nil { Task { await refreshEpisodes(of: value) } }
            // A detail that loads with no episodes is as unplayable as one that failed to load (#3524):
            // drop the match and let the next one try, while another match is left. A config-center entry
            // keeps its page instead — it has no episodes by design, and dropping it would hide its settings.
            if value.episodes.isEmpty, ConfigCenter.page(of: value, site: client.site) == nil { onDetailFailed?() }
            // Start on the line watched last (#362), else on the season the title names when the lines are
            // seasons (#5329), else on one that can play: not one from a drive the viewer has no
            // way to sign in to.
            if selectedFlag == nil {
                if let existing = watchedFlag ?? seasonFlag { selectedFlag = existing }
                else {
                    if let matched = PreferredCloudLine.match(allFlags, hideFast: hideFastLines, order: cloudOrder) {
                        preferenceChosenFlag = matched.flag
                        preferenceNeedsManualPlay = !CloudDrive.canAutoPlayPreferred(matched.provider)
                    } else {
                        preferenceChosenFlag = nil
                    }
                    selectedFlag = preferenceChosenFlag ?? CloudDrive.preferredFlag(flags)
                }
            }
            #if os(tvOS)
            Task { try? await Task.sleep(for: .milliseconds(100)); playFocused = true }
            #endif
        } catch {
            guard !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "detail \(client.reportContext)", error)
            self.error = ErrorPresentation.reason(for: error)
            onDetailFailed?()
            #if os(tvOS)
            // The loading placeholder that held focus is gone: Retry in the hero takes it.
            Task { try? await Task.sleep(for: .milliseconds(100)); playFocused = true }
            #endif
        }
    }
    /// The page opened on the details kept when the video was played, up to six hours ago: the source is asked behind it,
    /// and episodes it has added since join the list (#10459). Without new ones the page stays as it is.
    private func refreshEpisodes(of shown: Video) async {
        guard let fresh = try? await client.detail(video.id), !fresh.episodes.isEmpty else { return }
        let names = { (video: Video) in Set(video.episodes.map { $0.flag + "\n" + $0.name }) }
        guard !names(fresh).subtracting(names(shown)).isEmpty else { return }
        await workOutEpisodeInfo(fresh.episodes)
        guard detail == shown else { return }
        Diagnostics.shared.record(.info, "catalog", "new episodes source=\(client.site.key) before=\(shown.episodes.count) now=\(fresh.episodes.count)")
        detail = fresh
        if let routePage { LoadedDetails.shared.keep(fresh, page: routePage, id: video.id) }
    }
    /// What this device knows shows at once; otherwise the lookup starts once the source's details are in (their
    /// synopsis and episodes help tell works of the same name apart).
    private func startTMDB() async {
        guard TMDBLookup.applies(to: client.site) else { return }
        let key = TMDBMatchStore.key(source: client.site.key, video: video.id)
        guard let detail else { _ = await tmdb.prepare(key: key); return }
        let request = TMDBMatch.Request(video: detail.keepingPoster(video.poster), listVideo: video,
                                        source: TMDBMatch.SourceRef(key: client.site.key, name: client.site.name))
        // AI-generated videos and short dramas aren't on TMDB: the page keeps the source's own data.
        guard !TMDBMatch.labeledNotOnTMDB(request) else { tmdb.skip(); return }
        await tmdb.run(key: key, request: request)
    }
    /// A video without episodes. A config center entry (a CatPawOpen bundle's, #311, or a Wex plugin's, #360) opens its page in the app.
    @ViewBuilder private func noEpisodes(_ detail: Video) -> some View {
        #if os(iOS) || os(macOS)
        if ConfigCenter.page(of: detail, site: client.site) != nil {
            Button { showsConfigCenter = true } label: { Label(L10n.text("Open Config Center"), systemImage: "gearshape") }
                .prominentButton()
                .accessibilityIdentifier("detail.configCenter")
        } else {
            Text(L10n.text("No playable sources were found for this video.")).foregroundStyle(.secondary)
        }
        #else
        if let page = ConfigCenter.page(of: detail, site: client.site) {
            if client.site.isCatPawOpen && ["/website", "/website/"].contains(page.path()) {
                PhonePanelButton(client: client, videoID: video.id)
            } else {
                driveFallback
            }
        } else {
            Text(L10n.text("No playable sources were found for this video.")).foregroundStyle(.secondary)
        }
        #endif
    }

    #if os(tvOS)
    private var driveFallback: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("This source's settings page can't open on this device. Sign in to your drives in Cloud Drive Accounts, and the source uses those sign-ins."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            RouteLink { CloudDriveView() } label: { Text(L10n.text("Cloud Drive Accounts")) }
                .controlButton(prominent: true)
                .accessibilityIdentifier("detail.cloudDriveAccounts")
        }
    }
    #endif
    #if os(iOS) || os(macOS)
    /// The config center's address now. Asking the bundle again gives its current port, which changes when iOS took
    /// back its socket while the app was suspended; the page's details can be older than that, or cached.
    private func configCenterAddress() async -> URL? {
        let fresh = try? await client.detail(video.id)
        return (fresh ?? detail).flatMap { ConfigCenter.page(of: $0, site: client.site) }
    }
    #endif
    /// The synopsis shown: translated while Translate is on (#6673).
    private func synopsisText(_ detail: Video) -> String {
        let original = originalSynopsis(detail)
        return translation.text(for: original) ?? original
    }
    /// The page's title shown: translated while Translate is on (#6673).
    private func shownTitle(_ name: String) -> String { followingLine(translation.text(for: currentVideo().name) ?? name) }
    /// A title for the season line chosen, when the lines are the title's seasons (#9360): 第二季 stayed on the page, and in
    /// its season menu, while the 第3季 line played.
    private func followingLine(_ name: String) -> String { SeasonTitles.title(name, following: activeFlag, among: allFlags) }
    /// The words Translate translates: the title and synopsis as the source gave them.
    private func translatableTexts(_ detail: Video) -> [String] { [currentVideo().name, originalSynopsis(detail)] }
    /// TMDB's story when it has one, else the source's synopsis.
    private func originalSynopsis(_ detail: Video) -> String {
        if let story = tmdb.details?.story, !story.isEmpty { return DetailScript.display(story) }
        // The Bilibili source adds a video's hot comments to its synopsis; the page lists its comments itself.
        if client.site.isBilibili, BilibiliAPI.isVideo(detail.id), let range = detail.synopsis.range(of: "—— 热门评论 ——") {
            return DetailScript.display(String(detail.synopsis[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return DetailScript.display(detail.synopsis)
    }
    /// The Bilibili source's UP主: the director it links to their space (`up_<mid>`).
    private var bilibiliCreator: (mid: Int, name: String)? {
        guard client.site.isBilibili, let credits = detail?.credits else { return nil }
        for credit in credits { if let mid = credit.category.flatMap(BilibiliAPI.creator(category:)) { return (mid, credit.name) } }
        return nil
    }
    /// Under the title: on Bilibili the UP主, Follow, and the account's like, coins and favourite (#256); on other
    /// sources the people they credit, when they link any to a listing of their works.
    @ViewBuilder private var sourceExtras: some View {
        if let detail {
            if client.site.isBilibili {
                VStack(alignment: .leading, spacing: 14) {
                    if let creator = bilibiliCreator { BilibiliCreatorRow(mid: creator.mid, name: creator.name, client: client) }
                    if BilibiliAPI.isVideo(detail.id) { BilibiliActionBar(bvid: detail.id) }
                }
            } else if let credits = detail.credits, credits.contains(where: { $0.category != nil }) {
                SourceCreditsRow(credits: credits, client: client)
            }
        }
    }
    /// Bilibili's related videos, after the episodes.
    @ViewBuilder private var sourceRelated: some View {
        if client.site.isBilibili, let detail, BilibiliAPI.isVideo(detail.id) { BilibiliRelatedRow(bvid: detail.id, client: client) }
    }
    /// The lookup's progress or its question, then TMDB's cast, facts and notice, under the page's own content.
    @ViewBuilder private var tmdbStatus: some View {
        #if os(tvOS)
        TMDBLookupStatus(lookup: tmdb, title: currentVideo().name)
        #else
        TMDBLookupStatus(lookup: tmdb, title: currentVideo().name,
                         matchDouban: detail.map(doubanApplies) == true ? { editingDouban = true } : nil)
        #endif
        // Typing a Douban link with the Siri Remote isn't worth a button on every Apple TV page; a match made on the
        // iPhone, iPad or Mac is per device, and a source's own Douban ID works everywhere.
        #if !os(tvOS)
        // A confirmed series joins the same My Shows list as Discover, however its page was opened (#9781).
        if embed == nil, detail != nil, tmdb.phase == .matched,
           TMDBLookup.applies(to: client.site), let details = tmdb.details, details.mediaType == .tv {
            SearchFollowControl(key: TMDBMatchStore.key(source: client.site.key, video: video.id),
                                details: details, answer: tmdb.answer)
        }
        // Without a TMDB match it is in that matcher's menu, in `TMDBLookupStatus`.
        if let detail, doubanApplies(detail), tmdb.phase != .notFound || currentVideo().name.isEmpty {
            Button { editingDouban = true } label: { Label(L10n.text("Match Douban Title"), systemImage: "link") }
                .accessibilityIdentifier("detail.douban.match")
        }
        #endif
    }
    /// Douban rates films and series, not the short dramas, uploads and music TMDB's lookup skips.
    private func doubanApplies(_ detail: Video) -> Bool {
        guard !TMDBMatch.skipsSource(key: client.site.key, api: client.site.api) else { return false }
        let request = TMDBMatch.Request(video: detail, listVideo: video,
                                        source: TMDBMatch.SourceRef(key: client.site.key, name: client.site.name))
        return !TMDBMatch.labeledNotOnTMDB(request)
    }
    /// Whether the page may search Douban by the video's name. A TMDB match brings its own Douban score, so with the
    /// TMDB lookup on this waits until TMDB found no work: every page asking Douban twice would trip its rate limit,
    /// which Discover's Douban lists share.
    private var searchesDouban: Bool {
        guard let detail, doubanApplies(detail) else { return false }
        guard TMDBMatch.enabled else { return true }
        return tmdb.details == nil && [.notFound, .failed, .ambiguous].contains(tmdb.phase)
    }
    private var doubanKey: String {
        DoubanRating.sourceKey(origin: client.origin, site: client.site, videoID: video.id)
    }
    private var doubanEditor: some View {
        DoubanSubjectEditor(current: DoubanRating.chosenSubject(for: doubanKey) ?? sourceDouban?.id) { match in
            DoubanRating.choose(match, for: doubanKey)
            sourceDouban = match
        }
    }
    private var doubanRating: DoubanRating.Score? {
        if let sourceDouban { return sourceDouban.score }
        if DoubanRating.chosenSubject(for: doubanKey) != nil || detail?.doubanID != nil || video.doubanID != nil { return nil }
        if let season = tmdb.answer?.match?.season ?? SeasonTitles.parse(detail?.name ?? video.name).season,
           let resolved = tmdb.douban?.season, resolved != season { return nil }
        return tmdb.douban
    }
    /// TMDB's facts (year, genres, length); the scores show beside them as badges (`ratingValues`).
    private var ratingFacts: String {
        tmdb.details?.facts ?? ""
    }
    private var ratingValues: [RatingValue] {
        tmdb.details?.ratingValues(douban: doubanRating) ?? doubanRating.map { [RatingValue.douban($0)] } ?? []
    }
    /// What the scores' badges need to open the title's page on their sites (#8751): TMDB's and IMDb's IDs from the
    /// lookup's details, Douban's subject from the match the score came from or the one the source itself gave.
    private var ratingLinkContext: RatingLinkContext {
        var context = RatingLinkContext(mediaType: tmdb.details?.mediaType ?? tmdb.answer?.match?.mediaType,
                                        tmdbID: tmdb.details?.id ?? tmdb.answer?.match?.id,
                                        name: tmdb.details?.name ?? detail?.name ?? video.name,
                                        year: tmdb.details?.year ?? (detail?.year ?? video.year).flatMap(Int.init),
                                        imdbID: tmdb.details?.imdbID)
        let douban = sourceDouban?.id ?? DoubanRating.chosenSubject(for: doubanKey) ?? detail?.doubanID ?? video.doubanID
        context.doubanID = douban.flatMap(DoubanRating.subjectID)
        return context
    }
    @ViewBuilder private var tmdbExtras: some View {
        if let details = tmdb.details {
            VStack(alignment: .leading, spacing: 22) {
                // As Discover's title page (#505): people, studios and genres open their own pages.
                if !details.cast.isEmpty { TMDBPeopleRow(title: L10n.text("Cast"), people: details.cast) }
                if details.crew.contains(where: { $0.profile != nil }) { TMDBPeopleRow(title: L10n.text("Crew"), people: details.crew) }
                #if os(tvOS)
                let studiosShown = false
                #else
                let studiosShown = details.studios?.isEmpty == false
                if studiosShown, let studios = details.studios { TMDBStudioRow(studios: studios) }
                #endif
                if !details.genres.isEmpty { TMDBGenreRow(details: details) }
                TMDBInfoGrid(details: details, studiosShown: studiosShown)
                // Beside the page's details on an iPad in landscape (`padSide`).
                if !splitsPage, let related = details.recommendations, !related.isEmpty {
                    TMDBRelatedRow(titles: related)
                }
                TMDBFooter(lookup: tmdb, title: currentVideo().name)
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
    private var bannerHeight: CGFloat {
        #if os(tvOS)
        // Leaves the synopsis in view under it.
        min(max(containerWidth * 0.38, 480), 680)
        #else
        min(max(containerWidth * 0.42, 280), 540)
        #endif
    }
    /// TMDB's backdrop banner once its picture is in, the source's cover and title until then.
    @ViewBuilder private var tmdbHero: some View {
        if let details = tmdb.details, let backdrop = details.backdrop, backdrop == loadedBackdrop {
            let banner = TMDBBanner(details: details, backdrop: backdrop, unmatched: tmdb.answer?.unmatched ?? "",
                                    suppliedDouban: doubanRating, fetchesDouban: false) { playControl }
            banner.frame(height: bannerHeight).transition(.opacity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                hero
                if !ratingFacts.isEmpty || !ratingValues.isEmpty {
                    FactsLine(values: ratingValues, size: 15) { Text(ratingFacts).foregroundStyle(.secondary) }
                }
            }.transition(.opacity)
        }
    }
    private var headerLayout: AnyLayout {
        #if os(iOS)
        if sizeClass == .compact { return AnyLayout(HStackLayout(alignment: .top, spacing: 16)) }
        #endif
        return AnyLayout(HStackLayout(alignment: .top, spacing: 24))
    }
    private var compactDetail: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }
    @ViewBuilder private func synopsis(_ detail: Video) -> some View {
        let text = synopsisText(detail)
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(text).foregroundStyle(.secondary)
                    .lineLimit(synopsisExpanded ? nil : synopsisLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                #if os(tvOS)
                if text.count > 100 {
                    Button(L10n.text(synopsisExpanded ? "Show Less" : "Show Full Synopsis")) { synopsisExpanded.toggle() }.controlButton()
                }
                #else
                // Translate beside Show Full Synopsis (#6673), when the words are in another language.
                let texts = translatableTexts(detail)
                if text.count > 100 || translation.phase != .original || translation.offers(texts) {
                    HStack(alignment: .top, spacing: 20) {
                        if text.count > 100 {
                            Button(L10n.text(synopsisExpanded ? "Show Less" : "Show Full Synopsis")) { synopsisExpanded.toggle() }
                                .buttonStyle(.plain).font(.subheadline.weight(.semibold)).frame(minHeight: 44, alignment: .leading)
                        }
                        DetailTranslateButton(translation: translation, texts: texts)
                    }
                }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Full width, so Down from the banner's buttons reaches Show Full Synopsis wherever they sit.
            .tvFocusSection()
        }
    }
    private var synopsisLineLimit: Int {
        #if os(tvOS)
        4
        #else
        3
        #endif
    }
    private var posterWidth: CGFloat {
        #if os(macOS)
        150
        #elseif os(iOS)
        compactDetail ? 104 : 150
        #else
        Layout.detailPoster
        #endif
    }
    private var isWide: Bool { containerWidth >= wideMinWidth }
    /// The details, with the list's poster when the details came without one.
    /// The details, under the ID the page was opened with: it is what History and Continue ask the source for again,
    /// and a source's details can carry another ID that asks for something else (#6032).
    private func currentVideo() -> Video { (detail ?? video).opened(as: video.id).keepingPoster(video.poster, headers: video.posterHeaders) }

    private func videoFavorite() -> FavoriteItem {
        .video(FavoriteVideo(origin: client.origin, site: client.site, video: currentVideo()))
    }

    /// The history line playing `episode` would write, for Mark as Watched and Unwatched (#3833).
    private func historyContext(_ episode: Episode) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: client.origin, site: client.site, video: currentVideo(), episode: episode)
    }

    /// Nothing follows `episode` on its line: marking it watched finishes the title (#3833).
    private func isLastEpisode(_ episode: Episode) -> Bool {
        EpisodePlaylist(currentVideo().episodes).next(after: historyContext(episode)) == nil
    }

    private func episodeFavorite(_ episode: Episode) -> FavoriteItem {
        .episode(FavoriteEpisode(video: FavoriteVideo(origin: client.origin, site: client.site, video: currentVideo()), episodeFlag: episode.flag, episodeName: episode.name, episodeID: episode.id))
    }

    @ViewBuilder private var playControl: some View {
        if let detail {
            // The episode watched last, or the next one once it is finished, so Play continues the video instead of
            // starting the line again (#593).
            let continuation = watchHistory?.continuation(in: detail.episodes)
            if let first = continuation ?? activeEpisodes.first ?? detail.episodes.first {
                let continues = first.id == continuation?.id
                // Beside the poster on a phone there is no room for both labels: Download drops to its icon.
                ViewThatFits(in: .horizontal) {
                    #if os(iOS)
                    // Change Source named where there is room (an iPad): the bare magnifying glass wasn't found (#3728).
                    HStack(spacing: 10) { playButton(first, continuation: continues); watchTogetherButton(first); downloadButton(iconOnly: false); videoFavoriteButton; searchOtherSourcesButton(labeled: true) }
                    #endif
                    HStack(spacing: 10) { playButton(first, continuation: continues); watchTogetherButton(first); downloadButton(iconOnly: false); videoFavoriteButton; searchOtherSourcesButton() }
                    HStack(spacing: 10) { playButton(first, continuation: continues); watchTogetherButton(first); downloadButton(iconOnly: true); videoFavoriteButton; searchOtherSourcesButton() }
                }
            } else {
                // No episodes to play, but the title can still be saved and sought on another source (#5490, #2434).
                HStack(spacing: 10) {
                    #if os(tvOS)
                    // Without a button here nothing on the page could take focus, and Back did nothing at all.
                    goBackButton(prominent: true).focused($playFocused)
                    #endif
                    videoFavoriteButton
                    searchOtherSourcesButton()
                }
            }
        } else if error == nil {
            // On Apple TV the hero fills the screen and the skeleton below it is off-screen: the
            // Play button's placeholder holds focus, so Back leaves the page instead of the app.
            SkeletonBlock(cornerRadius: 10).frame(width: 150, height: 40).loadingFocus(takeFocus: true) { dismiss() }
        } else {
            // The details failed: the title can still be saved and sought on another source, as a Bilibili
            // page already allows — neither needs the details, and a failed source is when another is wanted
            // (#5490, #2434). Cache alone stays bound to episodes.
            #if os(tvOS)
            // The error card's buttons are below the full-screen hero, out of the remote's reach,
            // so the hero offers them too; they hold focus, and Back leaves the page again.
            HStack(spacing: 10) {
                Button { startRequest { await loadDetail() } } label: { Label(L10n.text("Retry"), systemImage: "arrow.clockwise") }
                    .controlButton(prominent: true).tint(Brand.accent).appControlSize(.large)
                    .disabled(busy)
                    .focused($playFocused)
                    .accessibilityIdentifier("detail.retry")
                goBackButton(prominent: false)
            }
            #else
            HStack(spacing: 10) {
                videoFavoriteButton
                searchOtherSourcesButton()
            }
            #endif
        }
    }
    #if os(tvOS)
    private func goBackButton(prominent: Bool) -> some View {
        Button { dismiss() } label: { Label(L10n.text("Go back"), systemImage: "chevron.backward") }
            .controlButton(prominent: prominent).appControlSize(.large)
            .accessibilityIdentifier("detail.goBack")
    }
    #endif
    private func playButton(_ episode: Episode, continuation: Bool = false) -> some View {
        Button { startRequest { await play(episode) } } label: {
            HStack(spacing: 8) {
                if loadingEpisode == episode.id { PlateSpinner() } else { Image(systemName: "play.fill") }
                Text(L10n.text(continuation ? "Continue" : "Play"))
            }
            .font(.headline).lineLimit(1).fixedSize().padding(.horizontal, 8)
        }
        .controlButton(prominent: true).tint(Brand.accent).appControlSize(.large)
        .focused($playFocused)
    }
    private func downloadButton(iconOnly: Bool) -> some View {
        Button { choosingDownloads = true } label: {
            Label(L10n.text("Cache"), systemImage: "arrow.down.circle")
                .labelStyle(DownloadLabelStyle(iconOnly: iconOnly))
                .font(.headline).lineLimit(1).fixedSize()
        }
        .controlButton().appControlSize(.large).accessibilityLabel(L10n.text("Cache"))
    }
    /// Icon-only, beside Play and Download. An empty heart keeps the control color; a saved one is rose.
    /// Set as text in their font, so the button is as tall as theirs: a bare image made a smaller one on Apple TV.
    private var videoFavoriteButton: some View {
        let saved = store.favorites.contains(videoFavorite())
        let title = saved ? L10n.text("Remove %@ from favorites", currentVideo().name) : L10n.text("Add %@ to favorites", currentVideo().name)
        return Button { store.favorites.toggle(videoFavorite()) } label: {
            Group {
                if saved {
                    Text(Image(systemName: "heart.fill")).foregroundStyle(Brand.rose)
                } else {
                    Text(Image(systemName: "heart"))
                }
            }
            .font(.headline).lineLimit(1).fixedSize()
        }
        .controlButton().appControlSize(.large)
        .accessibilityLabel(title).help(title)
        .accessibilityIdentifier("detail.favorite")
        // The heart's menu puts the title in a video playlist (#6024); its episodes' menus put one episode in.
        .contextMenu { VideoPlaylistMenuItems(item: videoFavorite()) }
    }

    /// Searches every source for this title; Search shows the results (#2434). Selecting Search is the
    /// navigation: it switches tab, or pushes the page when Search lives under More. Dismissing as well
    /// popped that page and left a blank Search behind (#3382). Only a detail already on Search's own
    /// stack needs a dismiss to reveal the results underneath.
    private func searchOtherSources() {
        let wasOnSearch = store.section == .search
        store.searchVideos(currentVideo().name)
        if wasOnSearch { dismiss() }
    }

    /// Change Source on the page (#2434). On iPhone, iPad and the Mac the other sources' copies of the title come up over
    /// the page, as in the player (`DetailSourcesSheet`), with Search Other Sources under them. Discover's title page
    /// keeps its own picker. Apple TV has no such list and searches every source, as before; so does a page with no
    /// way to open another page on top of it.
    private func changeSource() {
        if let embed { embed.changeSource(); return }
        #if os(tvOS)
        searchOtherSources()
        #else
        if openRoute == nil { searchOtherSources() } else { changingSource = true }
        #endif
    }

    #if !os(tvOS)
    /// What was chosen in Change Source, done once its sheet has gone, so nothing is pushed or switched under a sheet
    /// still closing: another source's page for the title takes this one's place, so Back leaves the title however many
    /// sources were tried (#10350), or Search searches every source.
    private func finishSourceChoice() {
        guard let choice = sourceChoice else { return }
        sourceChoice = nil
        switch choice {
        case .searchAll:
            searchOtherSources()
        case .source(let match):
            // A page that isn't a route on the stack has nothing there to swap: the new one goes on top of it.
            guard let config = store.subscription, let open = (routePage == nil ? nil : swapRoute) ?? openRoute else { return }
            // This page's copy is dead (its details never loaded) and the title is a favorite: the copy
            // just chosen takes its place in Favorites, in the same spot (#4775). A page that loaded is
            // only being compared, so its favorite stays where it was.
            if detail == nil, error != nil {
                store.favorites.replace(videoFavorite(),
                                        with: .video(FavoriteVideo(origin: config.origin, site: match.site, video: match.video)))
            }
            let client = CatalogClient(site: match.site, origin: config.origin, jarURL: config.spiderURL).applying(config)
            open(Route { AnyView(CatalogDestination(video: match.video, client: client)) })
        }
    }
    #endif

    /// A room for this title, from this source for the viewer and from their own for everyone else.
    private func watchTogetherButton(_ episode: Episode) -> some View {
        let title = L10n.text("Watch Together")
        return Button { watchTogether(episode) } label: { Text(Image(systemName: watchTogetherSymbol)).font(.headline).lineLimit(1).fixedSize() }
            .controlButton().appControlSize(.large)
            .accessibilityLabel(title).help(title)
            .accessibilityIdentifier("detail.watchTogether")
    }
    /// Watch Together on a Bilibili video's page.
    var bilibiliTogether: (() -> Void)? { headlineEpisode.map { headline in { watchTogether(headline.episode) } } }
    private func watchTogether(_ episode: Episode) {
        let video = currentVideo()
        WatchTogether.shared.open(WatchTitle(video, details: tmdb.details).at(episode, in: video), copy: WatchCopy(client: client, video: video, episode: episode), store: store)
    }
    /// Change Source beside Play, Cache and the heart (`changeSource`).
    /// `labeled`: with its name, Change Source, where the row has room.
    private func searchOtherSourcesButton(labeled: Bool = false) -> some View {
        let title = L10n.text("Change Source")
        return Button { changeSource() } label: {
            Group {
                if labeled {
                    Label(L10n.text("Change Source"), systemImage: "magnifyingglass").labelStyle(DownloadLabelStyle(iconOnly: false))
                } else {
                    Text(Image(systemName: "magnifyingglass"))
                }
            }
            .font(.headline).lineLimit(1).fixedSize()
        }
        .controlButton().appControlSize(.large)
        .accessibilityLabel(title).help(title)
        .accessibilityIdentifier("detail.searchOtherSources")
    }
    /// The source's cover in TMDB's banner shape, so the page keeps its layout when TMDB's backdrop fades in, and for
    /// titles TMDB doesn't have.
    private var hero: some View {
        PosterBanner(poster: video.poster, headers: video.posterHeaders, title: shownTitle(video.displayName), subtitle: video.displayRemarks,
                     aspect: $artAspect) { playControl }
            .frame(height: bannerHeight)
    }
    /// The source's own tags (`vod_tag` / `vod_class` / `type_name`, folded into
    /// `Video.category`): tappable capsules that open the tag's listing on this
    /// source when it maps tags to category ids (`vod_tag_ids`, #3645) — a site's
    /// tags are category ids (tid), and a global search only finds titles whose
    /// name happens to contain the word — and that search the same tag across
    /// sources otherwise (#3222).
    private var tagCapsules: some View {
        let tags = video.tags(with: detail)
        // The detail answer is fresher than the listing's and usually carries `vod_tag_ids` itself.
        let ids = detail?.tagIDs ?? video.tagIDs
        return Group {
            if !tags.isEmpty {
                ChipRow {
                    ForEach(tags, id: \.self) { tag in
                        Chip(title: ContentText.display(tag)) {
                            if let id = ids?[tag] {
                                openRoute?(Route { AnyView(SiteView(site: client.site, origin: client.origin, jarURL: client.jarURL,
                                                                   category: TVCore.Category(id: id, name: tag))) })
                            } else {
                                store.searchVideos(tag)
                            }
                        }
                    }
                }
            }
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            // TMDB's banner at any width, so a matched title's page looks the same everywhere.
            if isWide || hasBackdrop {
                tmdbHero
                mediaBadgeRow()
                playbackBanner
                tmdbStatus
                tagCapsules
                if let detail, !synopsisText(detail).isEmpty {
                    synopsis(detail).font(.body).padding(.horizontal, 18).padding(.vertical, 14)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).frame(width: posterWidth)
                        .overlay { PosterImage(url: video.poster, headers: video.posterHeaders) }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    // As tall as the 2:3 poster, so the buttons line up with its bottom edge.
                    MinHeightLayout(minHeight: posterWidth * 1.5) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(shownTitle(video.displayName)).font(.title3.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                            if !video.remarks.isEmpty { Text(video.displayRemarks).font(.subheadline).foregroundStyle(.secondary) }
                            tagCapsules
                            if !ratingFacts.isEmpty || !ratingValues.isEmpty {
                                FactsLine(values: ratingValues, size: 15) {
                                    Text(ratingFacts).font(.subheadline).foregroundStyle(.secondary)
                                }.transition(.opacity)
                            }
                            mediaBadgeRow()
                            Spacer(minLength: 0)
                            playControl
                        }
                    }
                    Spacer(minLength: 0)
                }
                playbackBanner
                tmdbStatus
                if let detail { synopsis(detail) }
            }
        }
        .animation(.smooth(duration: 0.45), value: tmdb.details)
        .animation(.smooth(duration: 0.45), value: loadedBackdrop)
        .animation(.smooth(duration: 0.3), value: tmdb.phase)
        .task(id: tmdb.details?.backdrop) {
            // Into TMDBArtwork's cache, so the banner shows it at once.
            guard let backdrop = tmdb.details?.backdrop,
                  await TMDBArtwork.load(backdrop, maxPixels: TMDBBannerMetrics.backdropPixels) != nil,
                  !Task.isCancelled else { return }
            loadedBackdrop = backdrop
        }
    }
    private var hasBackdrop: Bool {
        tmdb.details?.backdrop != nil && tmdb.details?.backdrop == loadedBackdrop
    }
    @ViewBuilder private var episodePanel: some View {
        if let detail {
            if detail.episodes.isEmpty {
                noEpisodes(detail)
            } else {
                let items = activeEpisodes
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        #if os(tvOS)
                        if items.count > 1 {
                            episodeOrderButton(count: items.count)
                            if offersEpisodeFileNames(items) { episodeFileNameButton }
                        } else {
                            Text(L10n.text("Episodes")).font(.headline)
                        }
                        #else
                        Text(L10n.text("Episodes")).font(.headline)
                        Text("\(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        if items.count > 1 {
                            episodeOrderButton
                            if offersEpisodeCovers(items) { episodeCoverButton }
                            if offersEpisodeFileNames(items) { episodeFileNameButton }
                        }
                        #endif
                        if SeasonsButton.offered(for: video, episodes: items.count, site: client.site) {
                            SeasonsButton(video: video, client: client, shownName: followingLine(video.name), play: playSeasonEpisode)
                        }
                        Spacer(minLength: 8)
                        if flags.count == 1, !activeFlag.isEmpty {
                            Text(SourceLabel(activeFlag).text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    flagPicker
                    episodeList(items)
                }
            }
        }
    }
    @ViewBuilder private var flagPicker: some View {
        if flags.count > 1 {
            #if os(tvOS)
            ChipRow {
                HStack(spacing: 8) {
                    ForEach(flags, id: \.self) { flag in
                        Chip(title: flag.isEmpty ? L10n.text("Play") : ContentText.display(flag), selected: flag == activeFlag) { preferenceChosenFlag = nil; selectedFlag = flag }
                    }
                }
            }.tvFocusSection()
            #else
            SourceStrip(items: flags.map { .init(id: $0, name: $0.isEmpty ? L10n.text("Play") : $0) }, selection: activeFlag) { preferenceChosenFlag = nil; selectedFlag = $0 }
            #endif
        }
    }
    #if os(tvOS)
    /// On Apple TV the heading itself turns the list around (倒序): one glass button whose arrow shows the order,
    /// up for the first episode first, down for the last.
    private func episodeOrderButton(count: Int) -> some View {
        Button { reversesEpisodes.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: reversesEpisodes ? "arrow.down" : "arrow.up").contentTransition(.symbolEffect(.replace))
                Text(L10n.text("Episodes"))
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .glassPill()
        .accessibilityLabel(L10n.text("Reverse Order"))
        .accessibilityAddTraits(reversesEpisodes ? .isSelected : [])
        .accessibilityIdentifier("episodes.reverse")
    }

    /// 文件名 beside the heading (#1981): cycles TMDB titles → file names → compact chips (短剧模式) → back.
    private var episodeFileNameButton: some View {
        Button { cycleEpisodeStyle() } label: {
            Image(systemName: episodeStyleSymbol)
        }
        .glassPill()
        .accessibilityLabel(L10n.text(episodeStyleLabel))
        .accessibilityAddTraits(EpisodeTitleStyle.normalized(episodeTitleStyle) != .summary ? .isSelected : [])
        .accessibilityIdentifier("episodes.fileNames")
    }
    #else
    /// The small button beside the episode count that turns the lists around (倒序).
    private var episodeOrderButton: some View {
        // Clearing the chosen page lets a paged list land on the end the new order starts from (#9078):
        // the last page in 倒序, unless a current episode's page is where it opens.
        Button { reversesEpisodes.toggle(); episodePage = nil } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(reversesEpisodes ? Brand.accent : Color.secondary)
                .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text("Reverse Order"))
        .accessibilityLabel(L10n.text("Reverse Order"))
        .accessibilityAddTraits(reversesEpisodes ? .isSelected : [])
        .accessibilityIdentifier("episodes.reverse")
    }

    /// The row opened into a grid under its heading, or folded back (#11375). Remembered, so a viewer who prefers the grid
    /// has it on every title.
    private func expandEpisodes(_ expands: Bool) {
        // Folding from far down a long grid would leave the page somewhere below the episodes.
        if !expands { episodesTop.reveal() }
        withAnimation(ContinuousMotion.settle) { expandsEpisodes = expands }
    }

    /// Under the row, and where All is while the grid is open, so it folds from either end.
    private func episodeExpandButton(_ expands: Bool) -> some View {
        Button { expandEpisodes(expands) } label: {
            HStack(spacing: 5) {
                Text(L10n.text(expands ? "Expand" : "Collapse"))
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).rotationEffect(.degrees(expands ? 0 : 180))
            }
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            .padding(.horizontal, 14).frame(minHeight: 32)
            .glassOrFill(.regular.interactive(), Color.clear, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(expands ? "episodes.expand" : "episodes.collapse")
    }

    /// The small button beside 倒序 that turns the episode lists into picture tiles (选集封面), for a source
    /// TMDB has no stills for: its own cover on every tile, the episode's number over it.
    /// Not while TMDB's own pictures are the tiles, or may still come: it would change nothing.
    private func offersEpisodeCovers(_ items: [Episode]) -> Bool { !tmdbPending && tmdb.episodeTiles(items, among: detail?.episodes ?? []).isEmpty }
    private var episodeCoverButton: some View {
        // The chips hide the covers: asking for covers then leaves the chips.
        let shown = showsEpisodeCovers && !showsCompactEpisodes
        return Button {
            showsEpisodeCovers = !shown
            if showsCompactEpisodes { episodeTitleStyle = EpisodeTitleStyle.summary.rawValue }
        } label: {
            Image(systemName: shown ? "photo.fill" : "photo")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(shown ? Brand.accent : Color.secondary)
                .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text("Episode Covers"))
        .accessibilityLabel(L10n.text("Episode Covers"))
        .accessibilityAddTraits(shown ? .isSelected : [])
        .accessibilityIdentifier("episodes.covers")
    }

    /// The small button beside 选集封面 (文件名, #1981): cycles TMDB titles → the source's file names (so the 2160p
    /// or Dolby Vision copy is found without opening each episode) → compact chips (短剧模式, small episode-number
    /// tiles for a long short drama) → back to TMDB's titles.
    private var episodeFileNameButton: some View {
        Button { cycleEpisodeStyle() } label: {
            Image(systemName: episodeStyleSymbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EpisodeTitleStyle.normalized(episodeTitleStyle) != .summary ? Brand.accent : Color.secondary)
                .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text(episodeStyleLabel))
        .accessibilityLabel(L10n.text(episodeStyleLabel))
        .accessibilityAddTraits(EpisodeTitleStyle.normalized(episodeTitleStyle) != .summary ? .isSelected : [])
        .accessibilityIdentifier("episodes.fileNames")
    }
    #endif

    /// 文件名 only where the episodes are picture tiles, the only place it changes anything: TMDB's titles on them,
    /// or 选集封面's tiles, whose short labels (第1集) hide the file names too. Discover's title page always has tiles.
    /// Asked of what the tiles themselves are made from, never matched again here: the button must show wherever they do.
    /// `titled`: whether the page has TMDB's episodes for them, from a caller that already knows.
    private func offersEpisodeFileNames(_ items: [Episode], titled: Bool? = nil) -> Bool {
        guard items.count > 1 else { return false }
        if showsEpisodeCovers { return true }
        if let titled { return titled }
        #if os(tvOS)
        return !tmdbPending && !tmdb.episodeTiles(items, among: detail?.episodes ?? []).isEmpty
        #else
        return !watchStills(items).isEmpty
        #endif
    }

    /// What the pickers show for an episode: its short label when its line has them, else its name without the size tag.
    private func episodeTitle(_ episode: Episode) -> String {
        EpisodeLabels.displayLabel(episodeLabels[episode.id] ?? EpisodeRow.title(episode.name))
    }

    /// The title for Apple TV's single-line middle-truncated rows (#6801). A date-led netdisk name with no parsed label
    /// truncates to the same "2026…[1](1)" for every episode, hiding the only part that tells them apart. Fall back to
    /// that part (第5期下, E12, the air date) via `pickerTitle`; other platforms keep their existing title.
    private func episodeDistinguishableTitle(_ episode: Episode) -> String {
        #if os(tvOS)
        if let label = episodeLabels[episode.id] { return EpisodeLabels.displayLabel(label) }
        if let key = EpisodeLabels.pickerTitle(episode.name, label: nil) { return key }
        #endif
        return episodeTitle(episode)
    }

    /// The episodes in the order the lists show them. Only the lists: Play and the next episode still follow the source.
    private func shownOrder(_ items: [Episode]) -> [Episode] { reversesEpisodes ? items.reversed() : items }

    private func episodeList(_ items: [Episode]) -> some View {
        // A chip fits about six characters before it truncates (《一…); longer names get rows.
        let longNames = (items.map { episodeTitle($0).count }.max() ?? 0) > 6
        // Under a full-width banner, long names fill columns rather than one stretched list.
        let rowColumns = isWide ? [GridItem(.adaptive(minimum: 320), spacing: 8)] : [GridItem(.flexible())]
        // TMDB's stills, when it lined up any of the episodes and has pictures (`episodeTiles`, #6537);
        // without pictures the small chips read better than empty tiles. While TMDB is still looking, tiles with the
        // episode numbers, so its stills fade into the same tiles instead of chips turning into tiles.
        let stills = tmdb.episodes(items, among: detail?.episodes ?? [])
        let showsStills = items.count > 1 && !showsCompactEpisodes && (showsEpisodeCovers || !tmdb.episodeTiles(items, among: detail?.episodes ?? []).isEmpty || (tmdbPending && items.count <= 60))
        let columns = showsStills ? [GridItem(.adaptive(minimum: splitsPage ? 140 : TMDBMetrics.episodeTile), spacing: TMDBMetrics.spacing, alignment: .top)]
            : longNames ? rowColumns : [GridItem(.adaptive(minimum: episodeMin), spacing: 8)]
        // The episode playing, else the one watched last, so it reads as the current one in the grid (#2572).
        // As in watchedFlag: watchChannel only exists off tvOS, and only iOS reads it here.
        #if os(iOS)
        let currentID = (playingHere ?? watchHistory?.context)?.episode(in: items)?.id
        #else
        let currentID = watchHistory?.context.episode(in: items)?.id
        #endif
        let marks = watchMarks(items)
        return LazyVGrid(columns: columns, spacing: showsStills ? TMDBMetrics.spacing : longNames ? 4 : 8) {
            ForEach(shownOrder(items)) { episode in
                let saved = download(episode)
                Group {
                    if showsStills {
                        Button { startRequest { await play(episode) } } label: {
                            TMDBEpisodeTile(name: episodeTitle(episode), info: stills[episode.id], detail: episodeDetails[episode.id],
                                            current: episode.id == currentID, loading: loadingEpisode == episode.id, width: nil,
                                            backdrops: tmdb.episodeBackdrops.isEmpty && showsEpisodeCovers
                                                ? [episodeCoverPoster.poster].compactMap { $0 } : tmdb.episodeBackdrops,
                                            backdropHeaders: tmdb.episodeBackdrops.isEmpty && showsEpisodeCovers
                                                ? episodeCoverPoster.posterHeaders : [:],
                                            watch: marks.state(episode.id), source: episode.name)
                        }
                        .tmdbCardButton()
                        .overlay(alignment: .topTrailing) { if saved?.status == .completed { DownloadedBadge().padding(4) } }
                        .accessibilityLabel(episode.name)
                    } else if longNames {
                        // #6801: on Apple TV a date-led netdisk name has no short label, and middle truncation keeps
                        // only the identical head/tail. Show the part that tells episodes apart (第5期下, E12, date).
                        let rowTitle = episodeDistinguishableTitle(episode)
                        EpisodeRow(name: episode.name, label: rowTitle, file: episodeDetails[episode.id],
                                   current: episode.id == currentID, loading: loadingEpisode == episode.id, download: saved,
                                   watch: marks.state(episode.id)) {
                            startRequest { await play(episode) }
                        }
                    } else {
                        Chip(title: episodeTitle(episode), selected: loadingEpisode == episode.id || episode.id == currentID, fill: true,
                             subtitle: episodeDetails[episode.id], read: marks.state(episode.id).isWatched,
                             progress: marks.state(episode.id).progress) { startRequest { await play(episode) } }
                            .overlay(alignment: .topTrailing) { if saved?.status == .completed { DownloadedBadge() } }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if store.favorites.contains(episodeFavorite(episode)) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: DownloadMetrics.thumb > 60 ? 18 : 12, weight: .semibold))
                            .foregroundStyle(Brand.rose)
                            .padding(4)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .contextMenu {
                    // The file name a label stands for: its resolution and codec can matter on a netdisk line.
                    if episodeLabels[episode.id] != nil { Text(episode.name) }
                    FavoriteMenuButton(item: episodeFavorite(episode), name: episode.name)
                    WatchedMenuButtons(context: historyContext(episode), lastEpisode: isLastEpisode(episode))
                    chooseQualityButton(episode)
                    if saved == nil || saved?.status == .failed {
                        Button(L10n.text("Cache"), menuIcon: "arrow.down.circle") {
                            DownloadLibrary.shared.download(DownloadSource(site: client.site, videoID: video.id, episode: episode),
                                                            title: video.name, poster: video.poster, posterHeaders: video.posterHeaders)
                        }
                    } else if let saved {
                        Button(L10n.text(saved.status == .completed ? "Delete from Cache" : "Cancel Caching"), menuIcon: "trash", role: .destructive) {
                            DownloadLibrary.shared.remove([saved.id])
                        }
                    }
                }
            }
        }
        #if os(tvOS)
        // Room for the focused glass row, which grows toward the trailing edge.
        .padding(.trailing, 16).padding(.vertical, 6)
        #endif
        .tvFocusSection()
        .animation(.smooth(duration: 0.4), value: showsStills)
    }
    /// Mac and iPad, under the banner: TMDB hasn't answered yet. Short-drama-length lists stay chips (see episodeList).
    private var tmdbPending: Bool {
        #if os(tvOS)
        false
        #else
        isWide && (tmdb.phase == .looking || (tmdb.phase == .idle && TMDBLookup.applies(to: client.site)))
        #endif
    }
    private var episodeMin: CGFloat {
        #if os(tvOS)
        170
        #else
        // Room for 第 10 集 / 第01集 without an ellipsis.
        100
        #endif
    }
    private func download(_ episode: Episode) -> DownloadItem? {
        DownloadLibrary.shared.item(for: DownloadSource(site: client.site, videoID: video.id, episode: episode))
    }
    /// `asking`: the episode menu's Choose Quality, which asks even when a quality would play by itself.
    /// `seasonVideo`: the season title the episode belongs to when it was picked from the merged seasons list
    /// (`SeasonsSheet`), so history keeps that season, not this page's; nil for this page's own episodes.
    private func play(_ episode: Episode, asking: Bool = false, from seasonVideo: Video? = nil) async {
        guard !busy else { return }
        let owner = seasonVideo ?? currentVideo()
        // Picking the episode watched last picks it up where it stopped; any other starts at 0 (#593). Another
        // season's episode names repeat this one's, so its resume is not read off this page's history.
        let resume = seasonVideo == nil ? resumePosition(for: episode) : nil
        // A downloaded episode plays from the device: no link to fetch, and it works offline. The cache is keyed
        // by this page's video, so another season's episode never takes that shortcut.
        if seasonVideo == nil, let saved = download(episode), saved.status == .completed {
            offeredSignIn = nil
            store.playing = store.savedChannel(saved)
            return
        }
        // A drive line goes to the plugin even without an app sign-in: the plugin asks for its account itself, with
        // its own code, which the app shows (PluginSignIn, or the bundle's sign-in below).
        busy = true; loadingEpisode = episode.id
        withAnimation(.smooth(duration: 0.2)) { playbackIssue = nil }
        defer { busy = false; if !choosingQuality { loadingEpisode = nil } }
        do {
            let plan = try await client.preparePlayback(episode)
            try Task.checkCancellation()
            if plan.choices.count > 1 {
                RememberedQuality.noteChoices(in: plan, for: client.site.key)
                // The last quality picked for this source, else the app's default (Settings › Playback › Default Quality), plays
                // without asking (#2609, #1708); the player's Quality menu switches (#2500).
                if !asking, let choice = RememberedQuality.automaticChoice(in: plan, for: client.site.key) {
                    do {
                        let playback = store.subscription.map { client.applying($0) } ?? client
                        let resolved = try await playback.resolvePlayback(plan, choice: choice)
                        try Task.checkCancellation()
                        startPlaying(store.catalogChannel(resolved, video: owner, episode: episode, client: playback, resumePosition: resume))
                    } catch {
                        if error is CancellationError { throw error }
                        // That quality no longer plays: forget it and ask which to use instead.
                        RememberedQuality.forget(for: client.site.key)
                        pendingPlan = plan; pendingEpisode = episode; pendingVideo = seasonVideo; choosingQuality = true
                    }
                } else {
                    pendingPlan = plan; pendingEpisode = episode; pendingVideo = seasonVideo; choosingQuality = true
                }
            } else {
                let playback = store.subscription.map { client.applying($0) } ?? client
                let resolved = try await playback.resolvePlayback(plan, choice: plan.choices[0])
                try Task.checkCancellation()
                startPlaying(store.catalogChannel(resolved, video: owner, episode: episode, client: playback, resumePosition: resume))
            }
        } catch { fail(episode, error); return }
        // It plays (or a quality is being chosen, whose resolve settles it): no sign-in is owed any more.
        if !choosingQuality { offeredSignIn = nil }
    }
    /// A quality plays without asking (#2609), so the episode's menu is one place another is picked, beside the
    /// player's Quality menu: it asks, and the new pick is remembered. Only for a source seen offering several.
    @ViewBuilder private func chooseQualityButton(_ episode: Episode) -> some View {
        if RememberedQuality.offersSeveral(client.site.key) {
            Button(L10n.text("Choose quality"), menuIcon: "slider.horizontal.3") {
                startRequest { await play(episode, asking: true) }
            }
        }
    }
    private func resolve(_ plan: PlaybackPlan, choice: PlaybackChoice, episode: Episode) async {
        busy = true; loadingEpisode = episode.id
        defer { busy = false; pendingPlan = nil; pendingEpisode = nil; pendingVideo = nil; loadingEpisode = nil }
        do {
            let playback = store.subscription.map { client.applying($0) } ?? client
            let resolved = try await playback.resolvePlayback(plan, choice: choice)
            try Task.checkCancellation()
            startPlaying(store.catalogChannel(resolved, video: pendingVideo ?? currentVideo(), episode: episode, client: playback,
                                              resumePosition: pendingVideo == nil ? resumePosition(for: episode) : nil))
            RememberedQuality.remember(choice.name, for: client.site.key)
            offeredSignIn = nil
        } catch { fail(episode, error) }
    }
    /// Another season's episode plays at the top of this page too, as this page's own do.
    private func startPlaying(_ channel: Channel) {
        if let scope = channel.historyContext?.id, !watchScopes.contains(scope), let page = watchScopes.first {
            store.keepInWatchPage(channel, of: page)
        }
        store.playing = channel
    }
    /// An episode picked from the merged seasons list plays as this page's own do, under its season's title;
    /// this season's own episodes keep this page's resume and cache.
    private func playSeasonEpisode(_ seasonVideo: Video, _ episode: Episode) {
        startRequest { await play(episode, from: seasonVideo.id == video.id ? nil : seasonVideo) }
    }
    private func retryAfterSignIn() {
        // Signed in: a further failure is a new one, not the kept sign-in's to answer.
        offeredSignIn = nil
        if let episode = playbackIssue?.episode { startRequest { await play(episode) } }
    }
    /// The same episode on another line, by the same rules automatic line fallback uses (#2560):
    /// exact name, else episode number, else a single-episode film. Nil when no other line has it (#3518).
    private func nextLineEpisode(after episode: Episode) -> Episode? {
        guard let episodes = detail?.episodes else { return nil }
        let context = PlaybackHistoryContext(origin: client.origin, site: client.site, video: currentVideo(), episode: episode)
        return EpisodePlaylist(episodes).alternates(for: context).first
    }
    /// The app's own sign-in for a drive, as `CatPawSignInView` shows it for a bundle without one of its own: the web
    /// page on a phone, else the code to scan. Playback resumes once the drive is signed in (#3514).
    @ViewBuilder private func ownDriveSignInView(_ drive: CloudProvider) -> some View {
        #if os(iOS)
        if let service = WebSignIn(rawValue: drive.rawValue) {
            WebSignInView(service: service, signedIn: { retryAfterSignIn() }) { CloudCodeSignIn(provider: drive, signedIn: { retryAfterSignIn() }) }
        } else {
            CloudCodeSignIn(provider: drive, signedIn: { retryAfterSignIn() })
        }
        #else
        CloudCodeSignIn(provider: drive, signedIn: { retryAfterSignIn() })
        #endif
    }
    /// A drive whose own sign-in has expired, from a plugin's error, or nil. Only messages that name a drive and say
    /// its sign-in is gone count ("夸克 Cookie 已失效，请重新登录", #3514) — not a drive's other failures ("百度网盘分享已失效").
    /// Only the drives the app signs in to itself are offered; 123pan, Guangya and Xunlei are left out.
    private static func expiredDrive(in message: String) -> CloudProvider? {
        let loginGone = message.range(of: "cookie", options: .caseInsensitive) != nil
            || message.contains("重新登录") || message.contains("重新登陆")
            || message.contains("登录已") || message.contains("登陆已")
            || message.contains("登录过期") || message.contains("登陆过期")
            || message.contains("请登录") || message.contains("请登陆")
            || message.contains("登录状态")
        guard loginGone else { return nil }
        let lower = message.lowercased()
        let drives: [(names: [String], provider: CloudProvider)] = [
            (["夸克", "quark"], .quark),
            (["uc网盘", "uc cookie", "uc登录", "uc登陆", "优汐"], .uc),
            (["百度", "baidu"], .baidu),
            (["115"], .pan115),
            (["阿里", "aliyun"], .aliyun),
            (["天翼"], .tianyi),
        ]
        return drives.first { $0.names.contains { lower.contains($0.lowercased()) } }?.provider
    }
    private func fail(_ episode: Episode, _ error: Error) {
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        // A CatPawOpen bundle without a drive's sign-in sends the viewer to its config center ("请先去配置中心登录夸克"):
        // its own sign-in for that drive runs here instead.
        let provider = client.site.isCatPawOpen ? CatPawSignIn.provider(for: error.localizedDescription) : nil
        // Otherwise a drive whose own login expired ("夸克 Cookie 已失效，请重新登录") offers the app's own sign-in for
        // that drive instead — the plugin has no sign-in of its own to run (#3514). Routing such a source through the
        // bundle's sign-in would fail, so the `isCatPawOpen` gate stays.
        let ownDrive = provider == nil ? Self.expiredDrive(in: error.localizedDescription) : nil
        // Retrying without signing in can fail in words that no longer name the drive (#6369): the banner is
        // cleared while the retry runs, so the sign-in it offered is kept aside (`offeredSignIn`) and the same
        // episode failing again keeps it, instead of the button vanishing for good.
        let kept = provider == nil && ownDrive == nil
            ? offeredSignIn.flatMap { $0.episode.id == episode.id && $0.episode.flag == episode.flag ? $0 : nil }
            : nil
        // A drive that needs signing in is expected, not a failure to report.
        if provider == nil && ownDrive == nil && kept == nil && !(error is CloudDriveLoginRequired) {
            Diagnostics.shared.failure("catalog", "play \(client.reportContext) flag=\(episode.flag)", error)
        }
        withAnimation(.smooth(duration: 0.25)) {
            if let provider {
                let message = provider == "ucToken"
                    // Signed in, but the bundle wants a token its own code gives; signing in again would change nothing.
                    ? L10n.text("You're signed in to UC, but this source plays UC accounts without premium through UC's TV app, which needs a token of its own. Get it once with the UC Browser app, or choose another line.")
                    : L10n.text("This source needs your %@ account for this line. Sign in with its code, and the episode plays.", CatPawSignIn.driveName(provider))
                playbackIssue = PlaybackIssue(episode: episode, message: message, signIn: provider)
            } else if let ownDrive {
                playbackIssue = PlaybackIssue(episode: episode, message: error.localizedDescription, ownSignIn: ownDrive)
            } else if let kept {
                // The token explanation is the banner's own; a kept sign-in otherwise shows the new error as it came.
                playbackIssue = PlaybackIssue(episode: episode,
                                              message: kept.signIn == "ucToken" ? kept.message : error.localizedDescription,
                                              signIn: kept.signIn, ownSignIn: kept.ownSignIn)
            } else {
                // Other plugins say in their own words what their sign-in needs.
                playbackIssue = PlaybackIssue(episode: episode, message: error.localizedDescription)
            }
            if playbackIssue?.signIn != nil || playbackIssue?.ownSignIn != nil { offeredSignIn = playbackIssue }
        }
    }

    /// This video's playback scopes (`PlaybackHistoryContext.id`); the details may carry another ID than the list's.
    private var watchScopes: Set<String> {
        let origin = client.site.origin(or: client.origin)
        return Set([video.id, detail?.id].compactMap { $0 }.map { EpisodeSkipSettings.scope(origin: origin, source: client.site.sourceKey, video: $0) })
    }
    /// Where the viewer stopped last time, for Continue. All history, a hidden source's too: its page is only reached
    /// on purpose (its own page, a favorite), and there resuming is what the viewer wants. Only Discover, which
    /// matches across sources by title, keeps to visible history (#2202).
    private var watchHistory: PlaybackHistoryEntry? {
        store.playbackHistory.entries.first { watchScopes.contains($0.context.id) }
    }
    /// The episodes' watched marks (#7263): worked out once per list, from the one history entry and the episode playing.
    private func watchMarks(_ items: [Episode]) -> EpisodeWatchMarks {
        #if os(iOS)
        EpisodeWatchMarks(entry: watchHistory, in: items, playing: playingHere)
        #else
        EpisodeWatchMarks(entry: watchHistory, in: items)
        #endif
    }
    /// Where an episode stopped last time, when it is the one watched last, on its line or another (#1300); any other
    /// starts at 0. After switching sources the new page's own history is empty, so the same episode watched partway
    /// on the source before goes on from there (#5388).
    private func resumePosition(for episode: Episode) -> Double? {
        if let same = watchHistory?.resumePosition(for: episode, among: currentVideo().episodes) { return same }
        let video = currentVideo()
        return store.playbackHistory.crossSourcePosition(for: episode, among: video.episodes, title: video.name, year: video.year)
    }
    /// The line of the episode playing, else of the one watched last, while the details still have it: the page opens
    /// on that line so the episode shows in its list, not on the first line (#362).
    private var watchedFlag: String? {
        guard let episodes = detail?.episodes else { return nil }
        #if os(iOS)
        let context = playingHere ?? watchHistory?.context
        #else
        let context = watchHistory?.context
        #endif
        return context?.episode(in: episodes)?.flag
    }
    /// The line naming the season this title names, when the lines are seasons (第1季…第4季 under a
    /// 第四季 title): the page opens on that season's episodes, not the first season's (#5329).
    /// Lines that name no season (4K线) never match, so ordinary lines are unchanged.
    private var seasonFlag: String? {
        // On Discover's page the season being looked at comes first: a media server's series holds every
        // season as a line under a name that names none (#10089).
        guard let season = embed?.season ?? SeasonTitles.parse(video.name).season else { return nil }
        return flags.first { SeasonTitles.parse($0).season == season }
    }

    #if os(iOS)
    // MARK: iPhone watch page

    private var watchLayout: Bool { WatchPage.applies(sizeClass, verticalSizeClass) }

    /// As in Bilibili's app: the player at the top, under the status bar, and the title, actions, synopsis and
    /// episodes scrolling below it. Full Screen grows the same player over the page, so playback carries on.
    @ViewBuilder private var watchBody: some View {
        let playerHeight = (containerWidth > 0 ? containerWidth : 390) * 9 / 16
        ZStack(alignment: .top) {
            if !fullScreen {
                VStack(spacing: 0) {
                    Color.clear.frame(height: playerHeight)
                    // Boxed: the details' deep type, copied by each of the page's modifiers below, made this getter 140 KB.
                    ScrollView { AnyView(watchDetails.padding(.horizontal, 16).padding(.top, WatchDetailsFade.height).padding(.bottom, 24)) }
                        .scrollIndicators(.never)
                        #if DEBUG
                        .modifier(QAScrollToFoot())
                        #endif
                        .modifier(WatchDetailsFade())
                }
            }
            watchPlayer
                .frame(height: fullScreen ? nil : playerHeight)
                .frame(maxWidth: .infinity, maxHeight: fullScreen ? .infinity : nil, alignment: .top)
        }
        // The status bar's strip above the player is the player's black.
        .background(alignment: .top) { Color.black.frame(height: playerHeight).ignoresSafeArea(edges: .top) }
        .background { if fullScreen { Color.black.ignoresSafeArea() } }
        // The clock and battery stay above the player, light on its black as iOS picks in either appearance (#514);
        // in Full Screen the player shows them with its controls (#901).
        .toolbar(.hidden, for: .navigationBar)
        .background { EdgeSwipeBack(enabled: !fullScreen, pictureHeight: playerHeight, goBack: leaveWatchPage) }
        .toolbar(.hidden, for: .tabBar)
        .background { HoldTabBarHidden(givesStripToPage: true) }
        .onAppear {
            store.watchPageScopes.formUnion(watchScopes)
            PlayerOrientation.holdPortrait(true)
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        }
        .onChange(of: watchScopes) { old, new in
            store.watchPageScopes.subtract(old.subtracting(new)); store.watchPageScopes.formUnion(new)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            phoneTurned()
        }
        .onDisappear {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            let unfolded = WatchPage.unfolded
            // Leaving the page ends its playback, as the full-screen player's Back does. Unfolding iPhone Duo to its
            // inner display hands playback over to the full-screen cover instead (#1967, #1528, #2103).
            if !unfolded {
                if watchChannel != nil { store.playing = nil }
                if resumingHere { store.cancelResume() }
            }
            store.watchPageScopes.subtract(watchScopes)
            store.watchPageScopes.subtract(store.switchedSourceScopes.filter { watchScopes.contains($0.value) }.map(\.key))
            if fullScreen {
                fullScreen = false
                if unfolded { PlayerOrientation.release(forcePortrait: false) } else { PlayerOrientation.set(landscape: false) }
            }
            turnedFullScreen = false
            PlayerOrientation.holdPortrait(false)
        }
        .sheet(isPresented: $showsAllEpisodes) { allEpisodes }
    }

    /// Let details scrolling up to the player disappear gradually (#5746), rather than cutting a row in half.
    /// Fade the viewport, not its scrolling contents, into the page's actual backdrop (including custom themes).
    /// The existing top padding keeps the first row clear when the page is at the top.
    private struct WatchDetailsFade: ViewModifier {
        static let height: CGFloat = 14
        @Environment(\.accessibilityReduceTransparency) private var reducesTransparency

        func body(content: Content) -> some View {
            content.mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [reducesTransparency ? .black : .clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.height)
                    Rectangle().fill(Color.black)
                }
                // Down to the screen's edge: a mask ends at the safe area, which cut the page off above the home bar (#10120).
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: iPad watch page

    private var showsPadPage: Bool { WatchPage.playsOnPad && !watchLayout }

    /// The iPhone's watch page with an iPad's room. In landscape the player and what the video is about stand at the left,
    /// and what to watch next at the right, each scrolling by itself; in portrait the player goes across the top. The
    /// player stays in view as the page scrolls, and Full Screen grows the same player over everything.
    private var padPage: some View {
        let margin: CGFloat = 20, size = padSize, split = splitsPage
        // 16:9, leaving the details at least two fifths of the height.
        let widest = split ? size.width - margin * 3 - min(max(size.width * 0.31, 260), 420) : size.width - margin * 2
        let width = max(min(widest, size.height * (split ? 0.62 : 0.5) * 16 / 9), 160), height = width * 9 / 16
        let left = split ? margin : (size.width - width) / 2
        return ZStack(alignment: .topLeading) {
            Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { padSize = $0 }
            if !fullScreen, size.width > 0 {
                HStack(alignment: .top, spacing: margin) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: height)
                        ScrollView { AnyView(watchDetails.padding(.top, 16).padding(.bottom, 24)) }
                            .scrollIndicators(.never)
                            .modifier(WatchDetailsFade())
                    }
                    .frame(width: split ? width : nil)
                    if split { padSide }
                }
                .padding(.horizontal, margin)
            }
            watchPlayer
                .frame(width: fullScreen ? nil : width, height: fullScreen ? nil : height)
                .frame(maxWidth: fullScreen ? .infinity : nil, maxHeight: fullScreen ? .infinity : nil)
                .clipShape(PadPlayerShape(fullScreen: fullScreen))
                .padding(.leading, fullScreen ? 0 : left)
        }
        .background { if fullScreen { Color.black.ignoresSafeArea() } }
        .toolbar(fullScreen ? .hidden : .automatic, for: .navigationBar)
        .toolbar(fullScreen ? .hidden : .automatic, for: .tabBar)
        // iOS 17's bar at the bottom ignores that hide once the page is open, and stayed over the picture (#9328).
        .background { if #unavailable(iOS 18), fullScreen { HoldTabBarHidden(givesStripToPage: true) } }
        .background { PadPlayerHold(playing: watchChannel != nil, fullScreen: fullScreen) }
        .onAppear { store.watchPageScopes.formUnion(watchScopes) }
        .onChange(of: watchScopes) { old, new in
            store.watchPageScopes.subtract(old.subtracting(new)); store.watchPageScopes.formUnion(new)
        }
        // Leaving the page ends its playback, as on the iPhone.
        .onDisappear {
            if watchChannel != nil { store.playing = nil }
            if resumingHere { store.cancelResume() }
            store.watchPageScopes.subtract(watchScopes)
            store.watchPageScopes.subtract(store.switchedSourceScopes.filter { watchScopes.contains($0.value) }.map(\.key))
            fullScreen = false
        }
    }

    /// What to watch next: the episodes, opened at the current one, then what Bilibili or TMDB recommends.
    private var padSide: some View {
        let bilibili = client.site.isBilibili && BilibiliAPI.isVideo(video.id)
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // A Bilibili video of one part has nothing to choose.
                    if detail != nil {
                        if !bilibili || activeEpisodes.count > 1 || flags.count > 1 { AnyView(episodePanel) }
                    } else if !bilibili, error == nil {
                        DetailSkeleton()
                    }
                    if bilibili {
                        BilibiliRelatedList(bvid: video.id, client: client)
                    } else if let related = tmdb.details?.recommendations, !related.isEmpty {
                        TMDBRelatedGrid(titles: related).transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
            .task(id: detail?.id) {
                guard let current = currentEpisodeID, let place = shownOrder(activeEpisodes).firstIndex(where: { $0.id == current }), place > 8 else { return }
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { reader.scrollTo(current, anchor: .center) }
            }
        }
        .environment(\.glassControls, true)
    }

    /// The X on the page's player: the video, or the wait for it, ends and the cover is back.
    private func stopPadPlayer() {
        requestTask?.cancel()
        if resumingHere { store.cancelResume() }
        store.cancelEpisodeSelection()
        if watchChannel != nil { store.playing = nil }
    }

    #if DEBUG
    @MainActor private static var qaOpenedAll = false
    #endif

    /// Stops any in-flight load, history resume, or active playback right away when leaving the watch page (#10937).
    private func leaveWatchPage() {
        requestTask?.cancel()
        if resumingHere { store.cancelResume() }
        dismiss()
    }

    private var resumingHere: Bool {
        store.resumingHistoryID.map { watchScopes.contains($0) } == true
    }

    /// An episode or a resume on this page, not just the title's details coming in.
    private var resolvingPlayback: Bool { loadingEpisode != nil || resumingHere }

    @ViewBuilder private var watchPlayer: some View {
        // One cover from opening the page to the first picture: the player's own wait stays under it, so nothing
        // swaps or flickers on the way.
        let covered = watchChannel == nil || (!playerStarted && !fullScreen)
        ZStack {
            if let channel = watchChannel {
                PlaybackView(channel: channel, watch: WatchPlayback(fullScreen: fullScreen, toggleFullScreen: toggleWatchFullScreen,
                                                                    leave: { if showsPadPage { stopPadPlayer() } else { leaveWatchPage() } }, stops: showsPadPage,
                                                                    started: { playerStarted = $0 }, opened: { playerSession = $0 }))
            }
            if covered { watchCover.transition(.opacity) }
        }
        .animation(covered ? .easeOut(duration: 0.35) : nil, value: covered)
        .onChange(of: watchChannel?.id) { old, new in
            // Next and auto-play leave the screen as the viewer left it, even if the last picture had no size.
            if old != nil, new != nil { startScreen = nil; return }
            playerStarted = false
            if new == nil {
                playerSession = nil
                if fullScreen { setFullScreen(landscape: false) }
                startScreen = nil
            } else if startScreen == nil {
                if startsFullScreen && !fullScreen { startScreen = .fullScreenWhenReady }
                // Started with the phone already sideways: Full Screen at once, as turning it would.
                if watchLayout { phoneTurned() }
            }
        }
        // A failed link or a cancelled choice leaves its message and the episode list back on the page.
        .onChange(of: resolvingPlayback) { _, resolving in
            guard !resolving, watchChannel == nil else { return }
            if fullScreen { setFullScreen(landscape: false) }
            startScreen = nil
        }
        // The viewer turned the player while it waited. Even if they turn it back, leave it their way.
        .onChange(of: verticalSizeClass) { _, size in
            if size == .compact, startScreen == .fullScreen { startScreen = nil }
        }
        .onChange(of: startLandscape) { _, landscape in
            guard let landscape, let session = playerSession else { return }
            defer { startScreen = nil }
            if session.error != nil {
                if fullScreen && startScreen == .fullScreen { setFullScreen(landscape: false) }
            } else if startScreen == .fullScreenWhenReady && !fullScreen {
                setFullScreen(landscape: landscape)
            } else if startScreen == .fullScreen, fullScreen, landscape, !PlayerOrientation.holding, PlayerOrientation.mask != .landscape {
                PlayerOrientation.set(landscape: true)
            }
        }
        .onDisappear { startScreen = nil }
    }

    /// A picture can arrive before its size. If the cover already fills the screen, wait for the size too
    /// before deciding which way to turn (#5015).
    private var startLandscape: Bool? {
        guard playerStarted, let startScreen, let session = playerSession else { return nil }
        guard watchLayout, startScreen != .inline, session.error == nil else { return false }
        let orientation = FullScreenOrientation.current()
        if startScreen == .fullScreen, orientation == .automatic {
            return session.pictureLandscape ?? PictureShape.landscape(session.subtitles.pictureSize)
        }
        return orientation.landscape(pictureLandscape: session.pictureLandscape)
    }

    /// The cover's words while it waits: the source finding the episode's link, then the page's player getting it ready.
    private func coverStatus(_ elapsed: TimeInterval) -> PlaybackWait {
        if let session = playerSession, let channel = watchChannel, loadingEpisode == nil {
            return session.wait(elapsed: elapsed, resume: channel.resumePosition, linesHint: false)
        }
        let progress = LoadingProgress.source(client.site, origin: client.origin, title: busyTitle)
        return PlaybackWait(message: progress.title, detail: progress.detail)
    }

    /// Only the viewer's Back or Full Screen button overrides Start in Full Screen for this start.
    private func toggleWatchFullScreen(landscape: Bool) {
        startScreen = playerStarted ? nil : (fullScreen ? .inline : .fullScreen)
        setFullScreen(landscape: landscape)
    }

    private func setFullScreen(landscape: Bool) {
        let entering = !fullScreen
        // A button's Full Screen stays until the viewer leaves it; turning the phone back upright ends only a
        // Full Screen the turning opened.
        if !entering { turnedFullScreen = false }
        withAnimation(.smooth(duration: 0.3)) { fullScreen = entering }
        guard PlayerOrientation.available else { return }
        // A landscape picture turns the phone; a portrait one fills the screen upright (or as Settings' Full Screen
        // Orientation says, #6813).
        if !entering { PlayerOrientation.set(landscape: false) } else if landscape { PlayerOrientation.set(landscape: true) }
    }

    /// Turning the phone sideways while its video plays opens Full Screen, as the player's button does, and turning
    /// it upright again returns to the page. The watch page holds the interface upright (`PlayerOrientation`), so it
    /// doesn't turn by itself: this listens to the phone's own turning instead.
    private func phoneTurned() {
        guard watchChannel != nil, PlayerOrientation.available, !PlayerOrientation.holding, scenePhase == .active else { return }
        switch UIDevice.current.orientation {
        case .landscapeLeft, .landscapeRight:
            guard !fullScreen, startScreen != .inline else { return }
            turnedFullScreen = true
            setFullScreen(landscape: true)
        case .portrait:
            guard fullScreen, turnedFullScreen else { return }
            setFullScreen(landscape: false)
        default:
            break
        }
    }

    /// The cover's Play: where the viewer stopped (the next episode once that one is finished), else the line's
    /// first episode.
    private func playWatchCover() {
        if let watchHistory, watchHistory.completed, let next = detail.flatMap({ watchHistory.continuation(in: $0.episodes) }) {
            startRequest { await play(next) }; return
        }
        if let watchHistory { store.resume(watchHistory); return }
        guard let first = activeEpisodes.first ?? detail?.episodes.first else { return }
        startRequest { await play(first) }
    }

    /// Before the picture: the cover across the top, blurred, while an episode starts. Otherwise (a video of several
    /// episodes waiting for one to be chosen, or an episode that failed, which the banner below explains) the cover
    /// shows clear, as Discover's page does, with Play.
    private var watchCover: some View {
        let starting = (detail == nil && error == nil) || busy || loadingEpisode != nil || store.resumingHistoryID != nil || watchChannel != nil
        let playable = watchHistory != nil || (activeEpisodes.first ?? detail?.episodes.first) != nil
        // The list's poster when there was one, so the picture doesn't change once the details arrive.
        let poster = video.poster != nil ? video : detail ?? video
        return WatchCoverBackdrop(poster: poster.poster, headers: poster.posterHeaders, loading: starting, clear: !starting) { coverStatus($0) }
            .contentShape(Rectangle())
            .overlay {
                if !starting, playable {
                    Button { playWatchCover() } label: {
                        Image(systemName: "play.fill").font(.system(size: 22, weight: .semibold))
                            .frame(width: 58, height: 58)
                            .glassSurface(.regular.interactive(), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Play"))
                    .accessibilityIdentifier("watch.play")
                }
            }
            .overlay(alignment: .topLeading) {
                // Always there, while an episode starts too: hidden until a tap, Back took two (#801). An iPad's page
                // has the navigation bar's Back, so its player only offers to stop what is starting.
                if !showsPadPage {
                    Button {
                        if fullScreen { toggleWatchFullScreen(landscape: false) } else { leaveWatchPage() }
                    } label: { Image(systemName: "chevron.backward").font(.headline).frame(width: 22, height: 22) }
                        .chromeButton()
                        .accessibilityLabel(L10n.text("Back"))
                        .padding(8)
                } else if watchChannel != nil || resolvingPlayback {
                    Button { stopPadPlayer() } label: { Image(systemName: "xmark").font(.headline).frame(width: 22, height: 22) }
                        .chromeButton()
                        .accessibilityLabel(L10n.text("Stop"))
                        .padding(8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if resolvingPlayback || watchChannel != nil {
                    Button { toggleWatchFullScreen(landscape: false) } label: {
                        PlayerIcon.image(fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.headline).frame(width: 22, height: 22)
                    }
                    .chromeButton()
                    .accessibilityLabel(L10n.text(fullScreen ? "Exit Full Screen" : "Full Screen"))
                    .accessibilityIdentifier("watch.fullScreen")
                    .padding(8)
                }
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
    }

    /// Under the player, as the Apple TV page: the title once and one quiet line of facts, the actions as a row of glass
    /// plates, the synopsis, then the episodes and TMDB's rows. A Bilibili video has its own page in the same manner,
    /// with the UP主, the account's actions, comments and related videos.
    private var watchDetails: some View {
        VStack(alignment: .leading, spacing: 20) {
            if client.site.isBilibili, BilibiliAPI.isVideo(video.id) {
                let saved = store.favorites.contains(videoFavorite())
                BilibiliPhoneVideoPage(bvid: video.id, title: currentVideo().name, synopsis: detail.map(synopsisText) ?? "",
                                       creator: bilibiliCreator, client: client, saved: saved,
                                       toggleSaved: { store.favorites.toggle(videoFavorite()) },
                                       download: detail?.episodes.isEmpty == false ? { choosingDownloads = true } : nil, together: bilibiliTogether,
                                       showsRelated: !splitsPage, player: watchChannel != nil && loadingEpisode == nil ? playerSession : nil) {
                    playbackBanner
                    if detail == nil, let error { errorCard(error) }
                } parts: {
                    if !splitsPage { watchEpisodes }
                }
            } else {
                LayoutDetail(page: .watch, title: layoutTitle, part: { name, _ in layoutPart(name) }) {
                    LayoutSections(page: .watch, title: layoutTitle, part: { name, _ in layoutSection(name) ?? layoutPart(name) }) { watchBlocks }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Its buttons are Liquid Glass, like the player's above them (#293).
        .environment(\.glassControls, true)
        .animation(.smooth(duration: 0.45), value: tmdb.details)
        .animation(.smooth(duration: 0.3), value: tmdb.phase)
    }

    @ViewBuilder private var watchBlocks: some View {
        watchHeading
        sourceExtras
        // Once the details are in, even with no episodes — and once they have failed, too: the heart
        // and Change Source need none, as a Bilibili page already allows (#5490).
        if detail != nil || error != nil { watchPlates }
        playbackBanner
        tmdbStatus
        if let detail { watchSynopsis(detail) }
        if detail != nil {
            if !splitsPage { watchEpisodes }
            tmdbExtras.padding(.top, 6)
        } else if let error {
            errorCard(error)
        } else {
            DetailSkeleton()
        }
    }
    private var watchHeading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(shownTitle(currentVideo().name)).font(.title3.weight(.bold)).fixedSize(horizontal: false, vertical: true)
            watchFactsRow
            if !ratingValues.isEmpty { RatingBadgeRow(values: ratingValues, size: 14).transition(.opacity) }
            mediaBadgeRow()
        }
    }

    // MARK: Layout projects (ScriptAssets/layouts/guide.md)

    private var layoutTitle: PageData.Title {
        let video = currentVideo()
        return .init(name: shownTitle(video.name), overview: detail.map(synopsisText) ?? "", genres: tmdb.details?.genres.joined(separator: " / ") ?? "", source: SourceLabel(client.site.name).text,
                     year: tmdb.details?.year ?? video.year.flatMap(Int.init), rating: tmdb.details?.rating, minutes: tmdb.details?.runtime.map { Double($0) },
                     poster: tmdb.details?.poster ?? video.poster, backdrop: tmdb.details?.backdrop)
    }
    /// The sections of the page as it is, for a script whose base is standard.
    private func layoutSection(_ name: String) -> AnyView? {
        switch name {
        case "heading": AnyView(watchHeading)
        case "extras": AnyView(sourceExtras)
        case "actions": layoutPart("Actions")
        case "banner": AnyView(playbackBanner)
        case "tmdb": AnyView(tmdbStatus)
        case "overview": detail.map { AnyView(watchSynopsis($0)) }
        case "episodes": layoutPart("Episodes")
        case "related": detail == nil ? nil : AnyView(tmdbExtras.padding(.top, 6))
        default: nil
        }
    }
    /// The page's blocks by the names a script has for them; they stand inside the page's margins.
    private func layoutPart(_ name: String) -> AnyView? {
        switch name {
        case "Heading": AnyView(VStack(alignment: .leading, spacing: 20) { watchHeading; sourceExtras; playbackBanner; tmdbStatus }.frame(maxWidth: .infinity, alignment: .leading))
        case "Actions": detail != nil || error != nil ? AnyView(watchPlates) : nil
        case "Overview": detail.map { video in AnyView(VStack(alignment: .leading, spacing: 8) { watchSynopsis(video) }) }
        case "Episodes":
            if detail != nil { splitsPage ? nil : watchEpisodes } else if let error { AnyView(errorCard(error)) } else { AnyView(DetailSkeleton()) }
        case "Related": detail == nil ? nil : AnyView(tmdbExtras)
        default: nil
        }
    }

    #if DEBUG
    /// `-qaScrollAnchor bottom`: the page opens scrolled to its foot, for screenshots. Only then: any default anchor,
    /// even `.top`, made the page follow its growing content down.
    private struct QAScrollToFoot: ViewModifier {
        func body(content: Content) -> some View {
            if UserDefaults.standard.string(forKey: "qaScrollAnchor") == "bottom" { content.defaultScrollAnchor(.bottom) } else { content }
        }
    }
    #endif

    /// TMDB's facts (2026 · Drama · ★ 7.0) once they are in, else the source's remarks and year.
    private var watchFactsLead: String {
        let video = currentVideo()
        let lead = tmdb.details == nil ? [video.displayRemarks, video.year ?? "", ratingFacts] : [ratingFacts]
        return lead.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Facts under the title, with the source name tappable to browse that source's catalog (#9111). Facts too long for
    /// one line keep their two, with the source under them.
    @ViewBuilder private var watchFactsRow: some View {
        let lead = watchFactsLead
        let source = SourceLabel(client.site.name).text
        if !lead.isEmpty || !source.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    if !lead.isEmpty { Text(lead).lineLimit(1) }
                    if !lead.isEmpty, !source.isEmpty { Text(verbatim: "·") }
                    if !source.isEmpty { watchSourceName(source) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    if !lead.isEmpty { Text(lead).lineLimit(2) }
                    if !source.isEmpty { watchSourceName(source) }
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .contentTransition(.opacity)
        }
    }

    @ViewBuilder private func watchSourceName(_ name: String) -> some View {
        if !client.site.hidden, client.site.canBrowse(jarURL: client.jarURL) {
            RouteLink { SiteView(site: client.site, origin: client.origin, jarURL: client.jarURL) } label: {
                HStack(spacing: 2) {
                    Text(name).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                // A finger's room around the small line, without moving what is beside it.
                .padding(.vertical, 12).padding(.horizontal, 8)
                .contentShape(.rect)
                .padding(.vertical, -12).padding(.horizontal, -8)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail.source")
        } else {
            Text(name).lineLimit(1)
        }
    }

    /// Three lines of the synopsis, as the Bilibili page's description: a tap shows the rest.
    @ViewBuilder private func watchSynopsis(_ detail: Video) -> some View {
        let text = synopsisText(detail)
        if !text.isEmpty {
            Button { withAnimation(.smooth(duration: 0.3)) { synopsisExpanded.toggle() } } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        .lineLimit(synopsisExpanded ? nil : 3).fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                    if text.count > 60 {
                        Text(L10n.text(synopsisExpanded ? "Show Less" : "More")).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail.synopsis")
            DetailTranslateButton(translation: translation, texts: translatableTexts(detail))
        }
    }

    /// Download and the heart, as glass plates with their words under them.
    private var watchPlates: some View {
        let saved = store.favorites.contains(videoFavorite())
        let title = saved ? L10n.text("Remove %@ from favorites", currentVideo().name) : L10n.text("Add %@ to favorites", currentVideo().name)
        return HStack(alignment: .top, spacing: 14) {
            // Caching needs episodes; the heart and Change Source don't (#5490, #2434).
            if detail?.episodes.isEmpty == false {
                Button { choosingDownloads = true } label: { WatchPlateLabel(symbol: "arrow.down.circle", caption: L10n.text("Cache")) }
                    .accessibilityLabel(L10n.text("Cache")).accessibilityIdentifier("detail.download")
            }
            if let episode = headlineEpisode?.episode {
                Button { watchTogether(episode) } label: { WatchPlateLabel(symbol: "person.2", caption: L10n.text("Together")) }
                    .accessibilityLabel(L10n.text("Watch Together")).accessibilityIdentifier("detail.watchTogether")
            }
            Button { store.favorites.toggle(videoFavorite()) } label: {
                WatchPlateLabel(symbol: "heart", caption: saved ? L10n.text("Saved") : L10n.text("Favorite"), on: saved)
            }
            .accessibilityLabel(title).accessibilityIdentifier("detail.favorite")
            Button { changeSource() } label: { WatchPlateLabel(symbol: "magnifyingglass", caption: L10n.text("Change Source")) }
                .accessibilityLabel(L10n.text("Change Source")).accessibilityIdentifier("detail.searchOtherSources")
        }
        .buttonStyle(.plain)
        .padding(.leading, -7)
    }

    #endif
}

#if !os(tvOS)
// MARK: Episode row

/// The iPhone watch page's 选集 row. Discover's title page shows it too (`DetailEmbed`), on iPad and the Mac as well.
extension VideoDetailView {
    /// What plays at the top of the page: one of this video's episodes, unless a standalone full-screen cover already
    /// owns playback (for example after folding iPhone Duo from its inner display to its outer display).
    private var watchChannel: Channel? {
        #if os(iOS)
        guard !store.fullScreenPlayerPresented, !store.watchLobbyPresented else { return nil }
        #endif
        // Its own episodes, or the same title switched to another source in its player (#3981).
        return store.playing.flatMap { channel in
            let scope = channel.historyContext?.id ?? ""
            return watchScopes.contains(scope) || watchScopes.contains(store.switchedSourceScopes[scope] ?? "") ? channel : nil
        }
    }
    /// What plays here when it is one of the page's own episodes, or this title's on another source. Another season
    /// picked in the player plays here too, but its episodes share this season's names and aren't in this list.
    private var playingHere: PlaybackHistoryContext? {
        guard let context = watchChannel?.historyContext,
              watchScopes.contains(context.id) || context.sourceKey != client.site.sourceKey else { return nil }
        return context
    }
    /// The episode playing, else the one watched last: marked in the list, which scrolls to it.
    private var currentEpisodeID: Episode.ID? {
        guard let episodes = detail?.episodes else { return nil }
        return (playingHere ?? watchHistory?.context)?.episode(in: episodes)?.id
    }

    /// As in Bilibili's 选集: one row of episodes that scrolls sideways to the one playing, and All for the full list.
    /// A video with one episode has no playback card on the watch page (its only episode is the video); show its
    /// source-supplied name beneath the line picker (#7556). On Discover's title page the row is the only way to play,
    /// so it always shows, under a heading with Change Source.
    /// Boxed: the section's type is deep (two layouts of its heading in `ViewThatFits`), and inside the page's own type it
    /// overflowed the iPhone's 1 MB main-thread stack in a Debug build while Swift built the type's metadata, the moment
    /// a title page opened (the simulator's stack is 8 MB). See #3849 for the player's.
    private var watchEpisodes: AnyView { AnyView(watchEpisodesContent) }

    @ViewBuilder private var watchEpisodesContent: some View {
        if let detail {
            if detail.episodes.isEmpty {
                if let embed { embeddedHeading(embed) }
                noEpisodes(detail)
            } else {
                let items = activeEpisodes
                let tile = compactTileWidth(items)
                let compact = tile != nil
                let stills = showsCompactEpisodes ? [:] : watchStills(items)
                // More than the row shows at once: there is something to open.
                let all = items.count > (compact ? 5 : 2), grid = all && expandsEpisodes
                VStack(alignment: .leading, spacing: 12) {
                    if items.count > 1 || embed != nil {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                episodesHeading(items)
                                Spacer(minLength: 8)
                                episodesSourceControls(items)
                                if grid { episodeExpandButton(false) } else if all { allEpisodesButton }
                                if embed != nil { embeddedCacheButton }
                            }
                            // Too wide for one line (a long season or source name, a large text size): the line ran off
                            // the screen's edge. The source and season then sit on a line of their own under the heading.
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    episodesHeading(items)
                                    Spacer(minLength: 8)
                                    if grid { episodeExpandButton(false) } else if all { allEpisodesButton }
                                    if embed != nil { embeddedCacheButton }
                                }
                                HStack(spacing: 8) { episodesSourceControls(items) }
                            }
                        }
                        .background { PagePlace.Finder(place: episodesTop) }
                        if embed != nil { embeddedSource }
                    } else if flags.count > 1 {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(L10n.text("Lines")).font(.headline)
                            // With one video but several lines, no episode card carries the size (#4762).
                            singleVideoSize
                        }
                    } else if flags.count == 1, !activeFlag.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(L10n.text("Lines")).font(.headline)
                            singleLineName
                            singleVideoSize
                        }
                    }
                    watchLines
                    if items.count > 1 || embed != nil {
                        // A long series in the same pages All uses (#9469): the row held every one of 365
                        // episodes to swipe through, with the ranges only inside All. The tabs sit over the
                        // row and the row shows one page; opening at the page holding the episode being
                        // watched, as All does. The selection is All's own, so the two agree.
                        let pages = EpisodePages.pages(count: items.count)
                        let current = currentEpisodeID.flatMap { id in items.firstIndex { $0.id == id } }
                        let page = pages.isEmpty ? nil : min(episodePage ?? EpisodePages.openingPage(holding: current, reversed: reversesEpisodes, in: pages), pages.count - 1)
                        if let page {
                            EpisodePageTabs(pages: pages, selection: page, reversed: reversesEpisodes) { episodePage = $0 }
                                .contentMargins(.horizontal, rowInset, for: .scrollContent).scrollClipDisabled()
                                .padding(.horizontal, -rowInset)
                        }
                        // Each page is a row of its own, so it opens at its start or at the episode playing.
                        episodeRow(page.map { Array(items[pages[$0]]) } ?? items, tile: tile, stills: stills, grid: grid).id(page)
                            // The next episode may be on another page: back to the one that holds it.
                            .onChange(of: currentEpisodeID) { episodePage = nil }
                        if all { episodeExpandButton(!grid).frame(maxWidth: .infinity) }
                    } else {
                        singleVideoName(items)
                    }
                }
            }
        }
    }

    /// 选集, the count and the order: kept on one line when the source or line name is long (#1260).
    @ViewBuilder private func episodesHeading(_ items: [Episode]) -> some View {
        Text(L10n.text("Episodes")).font(episodesFont).lineLimit(1).layoutPriority(1)
        Text("\(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
        if items.count > 1 {
            episodeOrderButton.glassOrFill(.regular.interactive(), Color.clear, in: Circle())
            if offersEpisodeCovers(items) { episodeCoverButton.glassOrFill(.regular.interactive(), Color.clear, in: Circle()) }
            if offersEpisodeFileNames(items) { episodeFileNameButton.glassOrFill(.regular.interactive(), Color.clear, in: Circle()) }
        }
    }

    /// Change Source on Discover's title page (else the only line's name), and the seasons.
    @ViewBuilder private func episodesSourceControls(_ items: [Episode]) -> some View {
        if let embed {
            changeSourceButton(embed)
        } else {
            singleLineName
        }
        if let seasonControl = embed?.seasonControl {
            seasonControl
        } else if SeasonsButton.offered(for: video, episodes: items.count, site: client.site) {
            SeasonsButton(video: video, client: client, shownName: followingLine(video.name), capsule: true, appColorScheme: embed?.appColorScheme, play: playSeasonEpisode)
        }
    }

    /// Cache on Discover's title page, as on the source's own page (#1777): a round glass button at the end of the
    /// heading line, like the order button, so it never pushes the source and season onto a line of their own.
    private var embeddedCacheButton: some View {
        Button { choosingDownloads = true } label: {
            Image(systemName: "arrow.down.circle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .glassOrFill(.regular.interactive(), Color.clear, in: Circle())
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text("Cache"))
        .accessibilityLabel(L10n.text("Cache"))
        .accessibilityIdentifier("discover.sources.cache")
    }

    private var allEpisodesButton: some View {
        Button { showsAllEpisodes = true } label: {
            // On one line, like Seasons beside it: it wrapped to 全/部 beside a line's name (#1260).
            HStack(spacing: 3) { Text(L10n.text("All")); Image(systemName: "chevron.right").font(.caption.weight(.semibold)) }
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 12).frame(minHeight: 32)
                .glassOrFill(.regular.interactive(), Color.clear, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("watch.allEpisodes")
    }

    /// The row itself, edge to edge. On the Mac, whose mouse wheel doesn't scroll sideways, a `ScrollStrip` with arrows.
    @ViewBuilder private func episodeRow(_ items: [Episode], tile: CGFloat?, stills: [Episode.ID: TMDBMatch.EpisodeInfo], grid: Bool) -> some View {
        let marks = watchMarks(items), overviews = TMDBEpisodeTile.hasOverviews(stills.values)
        // Once any episode in the row shows a TMDB still, every episode uses the same tile so unmatched
        // items (intros, extras) never leave a 54pt card ahead of 200pt stills (#10681).
        let pictures = !showsCompactEpisodes && (!stills.isEmpty || showsEpisodeCovers)
        if grid {
            let gap: CGFloat = pictures ? 12 : 8
            LazyVGrid(columns: [GridItem(.adaptive(minimum: pictures ? 160 : tile ?? 150), spacing: gap, alignment: .top)], spacing: pictures ? 16 : 8) {
                ForEach(shownOrder(items)) {
                    watchEpisodeCard($0, tile: tile, fill: true, info: stills[$0.id], overviews: overviews, pictures: pictures, watch: marks.state($0.id))
                }
            }
            .transition(ContinuousMotion.panelTransition)
        } else {
            let cards = LazyHStack(alignment: .top, spacing: pictures ? 12 : 8) {
                ForEach(shownOrder(items)) { watchEpisodeCard($0, tile: tile, info: stills[$0.id], overviews: overviews, pictures: pictures, watch: marks.state($0.id)) }
            }
                .scrollTargetLayout()
                .padding(.horizontal, rowInset)
            #if os(macOS)
            ScrollStrip(scrollTo: currentEpisodeID, overlayArrows: true) { cards }
                .padding(.horizontal, -rowInset)
                .transition(ContinuousMotion.panelTransition)
            #else
            // scrollPosition rather than ScrollViewReader: scrollTo also scrolls the page's vertical
            // scroll view, which pushed the title under the player.
            ScrollView(.horizontal) { cards }
                .scrollIndicators(.never)
                .modifier(FollowsEpisode(currentEpisodeID))
                // Edge to edge, unclipped: the tiles' glass shadow ran past the row and was cut off in a band (#293).
                .scrollClipDisabled()
                .padding(.horizontal, -rowInset)
                .transition(ContinuousMotion.panelTransition)
            #endif
        }
    }

    /// The page's margin, which the row and the lines run past to the screen's edges.
    private var rowInset: CGFloat { embed == nil ? 16 : 20 }
    /// Discover's title page heads its rows a little larger than the watch page does.
    private var episodesFont: Font { embed == nil ? .headline : .system(size: 19, weight: .semibold) }

    /// The current source opens the picker from the episode header.
    private func changeSourceButton(_ embed: DetailEmbed) -> some View {
        let sourceName = SourceLabel(client.site.name).parts.first ?? client.site.name
        return Button(action: embed.changeSource) {
            EpisodeDropdownLabel(title: sourceName)
        }
        .buttonStyle(.plain)
        .accessibilityHint(L10n.text("Change Source"))
        .accessibilityIdentifier("discover.sources.change")
    }

    /// The heading while the details load or when they failed or have no episodes: Change Source stays in reach.
    private func embeddedHeading(_ embed: DetailEmbed) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L10n.text("Episodes")).font(episodesFont).lineLimit(1)
                    Spacer(minLength: 8)
                    changeSourceButton(embed)
                    embed.seasonControl
                }
                // A long season or source name ran off the screen's edge: they go on a line of their own.
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Episodes")).font(episodesFont).lineLimit(1)
                    HStack(spacing: 8) {
                        changeSourceButton(embed)
                        embed.seasonControl
                    }
                }
            }
            embeddedSource
        })
    }

    /// The only line's name (a drive such as 夸克 or 百度, usually), as the title page shows it: with several the strip
    /// names them, and with one people couldn't tell which drive, or sign-in, a video needs until it played (#964).
    @ViewBuilder private var singleLineName: some View {
        if flags.count == 1, !activeFlag.isEmpty {
            Text(SourceLabel(activeFlag).text).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityIdentifier("watch.lineName")
        }
    }

    /// The file size of the only video, read from its file name ("18.4G"), when the name gives one. A single video has no
    /// episode card to carry it, so it sits beside the Lines heading, with one line or several (#4762). It keeps its
    /// width: a long line name gives way first.
    @ViewBuilder private var singleVideoSize: some View {
        if let size = activeEpisodes.first.flatMap({ episodeDetails[$0.id]?.size }), !size.isEmpty {
            Text(size).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                .accessibilityIdentifier("watch.fileSize")
        }
    }

    /// With one video on the selected line, show the name that would otherwise be hidden by the absent episode card.
    /// Keep it as text, so neither playback nor the existing size beside Lines changes. Long drive names wrap instead
    /// of being shortened to a compact episode label or cut off at the end.
    @ViewBuilder private func singleVideoName(_ items: [Episode]) -> some View {
        if let name = EpisodeFileInfo.singleEpisodeName(items) {
            Text(verbatim: name)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("watch.fileName")
        }
    }

    /// The lines, when there are several. Choosing one while an episode plays switches to it on that line.
    @ViewBuilder private var watchLines: some View {
        if flags.count > 1 {
            SourceStrip(items: flags.map { .init(id: $0, name: $0.isEmpty ? L10n.text("Play") : $0) }, selection: activeFlag) { flag in
                preferenceChosenFlag = nil; selectedFlag = flag; episodePage = nil
                guard playingHere != nil, let episodes = detail?.episodes else { return }
                let playing = episodes.first { $0.id == currentEpisodeID }
                // Seasons are not mirror lines: switching seasons restarts at the first episode (#5715).
                // `activeFlag` already follows `selectedFlag` here, so the current line comes from the playing episode.
                if let from = playing?.flag, SeasonTitles.isSeasonChange(from: from, to: flag),
                    let first = episodes.first(where: { $0.flag == flag }) {
                    if first.id != currentEpisodeID { startRequest { await play(first) } }
                    return
                }
                // The same episode on the new line, by the same rules automatic line fallback uses (#2560):
                // exact name, else episode number (drive files name episodes by file), else a single-episode
                // film — so switching lines keeps the episode instead of restarting at the first one (#3651, #3517).
                let same = (playingHere ?? watchHistory?.context)
                    .flatMap { EpisodePlaylist(episodes).alternates(for: $0).first { $0.flag == flag } }
                    ?? episodes.first { $0.flag == flag && $0.name == playing?.name }
                    ?? episodes.first { $0.flag == flag }
                if let same, same.id != currentEpisodeID { startRequest { await play(same) } }
            }
            // Edge to edge and unclipped, like the episodes, so the strip doesn't cut the chips' glass shadow (#293).
            .contentMargins(.horizontal, rowInset, for: .scrollContent).scrollClipDisabled()
            .padding(.horizontal, -rowInset)
        }
    }

    /// TMDB's episodes for picture tiles (`TMDBLookup.episodeTiles`); otherwise none, and the episodes keep their small
    /// cards. With 选集封面 on, every episode TMDB lined up counts, still or not (`episodes`, as on Discover's
    /// title page): the tiles stand on the source's cover where TMDB has no picture.
    private func watchStills(_ items: [Episode]) -> [Episode.ID: TMDBMatch.EpisodeInfo] {
        embed == nil && !showsEpisodeCovers ? tmdb.episodeTiles(items, among: detail?.episodes ?? []) : tmdb.episodes(items, among: detail?.episodes ?? [])
    }

    /// The width of the small tiles when every name is short (第1集, 01, 4K国语), or nil for two-line cards. The tiles
    /// are as wide as the widest name, at least 64 points: a fixed 64 cut off names of four or five characters such as
    /// 4K国语 or 第100集 (#290). Measures one name, in the same pass that checks their lengths.
    /// A watched tile's name shrinks a little beside its check (#10284).
    private func compactTileWidth(_ items: [Episode]) -> CGFloat? {
        var widest = "", widestUnits = 0, widestDetail = ""
        for item in items {
            let title = episodeTitle(item)
            // A number of any length is short: 第1000集 turned a long series' small tiles into cards (#8610).
            guard EpisodeCompactTiles.isShortTitle(title) else { return nil }
            // The line as text: the separators stand in for the badges' outlines (`EpisodeFileDetail`).
            if let detail = episodeDetails[item.id]?.compact, detail.count > widestDetail.count { widestDetail = detail }
            // Chinese and other wide characters take about twice the room of digits and Latin letters.
            let units = title.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
            if units > widestUnits { widest = title; widestUnits = units }
        }
        #if os(macOS)
        let font = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        let small = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .regular)
        #else
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        let small = UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .regular)
        #endif
        let text = max((widest as NSString).size(withAttributes: [.font: font]).width,
                       (widestDetail as NSString).size(withAttributes: [.font: small]).width)
        return EpisodeCompactTiles.width(measuredText: text)
    }

    /// An episode: a small tile for short names (第1集, 01), a two-line card for long ones, TMDB's still above the name
    /// when there is one. The one playing is filled with the accent, like the chosen line above it (#290). There is no
    /// per-episode favorite on this page.
    /// The video whose cover the picker's cards fall back to: the card it opened from, else its details.
    private var pickerPoster: Video { video.poster != nil ? video : detail ?? video }

    /// `card`: the expanded picker's picture card (`EpisodePickerCard`, iPhone and iPad, #6279).
    private func watchEpisodeCard(_ episode: Episode, tile: CGFloat?, fill: Bool = false, info: TMDBMatch.EpisodeInfo? = nil, overviews: Bool = false,
                                  pictures: Bool = false, card: Bool = false, list: Bool = false, watch: EpisodeWatchState = .unwatched, chosen: (() -> Void)? = nil) -> some View {
        let compact = tile != nil
        let current = episode.id == currentEpisodeID
        let saved = download(episode)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let detail = episodeDetails[episode.id]
        // DiscoverButton: on the Mac the card under the pointer gets the mouse-up that ends a drag of the row.
        return DiscoverButton {
            chosen?()
            // The episode already playing keeps playing.
            guard !(current && playingHere != nil) else { return }
            startRequest { await play(episode) }
        } label: {
            if list {
                FullEpisodeListLabel(name: episode.name, detail: detail, current: current, loading: loadingEpisode == episode.id,
                                     download: saved, watch: watch)
            } else if card {
                EpisodePickerCard(name: episodeTitle(episode), source: episode.name, label: episodeLabels[episode.id], info: info, detail: detail, current: current, loading: loadingEpisode == episode.id,
                                  downloaded: saved?.status == .completed, watch: watch, backdrops: tmdb.episodeBackdrops,
                                  poster: pickerPoster.poster, posterHeaders: pickerPoster.posterHeaders)
            } else if !showsCompactEpisodes && (info != nil || pictures || showsEpisodeCovers) {
                let fallback = tmdb.episodeBackdrops.isEmpty && (pictures || showsEpisodeCovers)
                TMDBEpisodeTile(name: episodeTitle(episode), info: info, detail: detail, current: current, loading: loadingEpisode == episode.id,
                                width: fill ? nil : 168,
                                backdrops: fallback
                                    ? [embed?.work.backdrop ?? pickerPoster.poster].compactMap { $0 } : tmdb.episodeBackdrops,
                                backdropHeaders: fallback && embed?.work.backdrop == nil
                                    ? pickerPoster.posterHeaders : [:],
                                showsOverview: embed != nil && overviews, watch: watch, source: episode.name)
                    .overlay(alignment: .topTrailing) { if saved?.status == .completed { DownloadedBadge().padding(4) } }
            } else {
                let alignment: Alignment = compact ? .center : .leading
                let title = HStack(spacing: 6) {
                    if loadingEpisode == episode.id { ProgressView().appControlSize(.small) }
                    else if watch.isWatched { WatchedCheck() }
                    VStack(alignment: compact ? .center : .leading, spacing: 1) {
                        // With the small line under it, a long name keeps to one line so the card keeps its height.
                        // Cut in the middle, not at the tail: drive filenames share a long common head and differ at
                        // the tail ("2026.09.04-花少世界…第1期上"), so tail truncation made episodes indistinguishable
                        // (#3574; same trick as poster titles, #3244).
                        Text(episodeTitle(episode)).lineLimit(compact || detail != nil ? 1 : 2).truncationMode(.middle).minimumScaleFactor(compact ? 0.65 : 1)
                            .multilineTextAlignment(compact ? .center : .leading)
                        if let detail { EpisodeFileDetail(detail: detail) }
                    }
                    .opacity(watch.isWatched && !current ? 0.6 : 1)
                }
                .font(.subheadline.weight(current ? .semibold : .regular))
                .foregroundStyle(current ? Brand.onAccent : Color.primary)
                .tint(current ? Brand.onAccent : nil)
                .padding(.horizontal, compact ? 8 : 12)
                let progressLine = Group {
                    if let progress = watch.progress {
                        EpisodeProgressLine(progress: progress).foregroundStyle(current ? Brand.onAccent : Color.primary)
                            .padding(.horizontal, compact ? 8 : 12).padding(.bottom, 5)
                    }
                }
                let glass = current ? GlassStyle.regular.tint(Brand.accent).interactive() : .regular.interactive()
                let fillColor = current ? Brand.accent : Color.primary.opacity(0.06)
                #if os(iOS)
                let fixedLongRail = UIDevice.current.userInterfaceIdiom == .phone && !compact && !fill
                #else
                let fixedLongRail = false
                #endif
                Group {
                    if fixedLongRail {
                        // The plain long-name rail card owns its fixed layout, rather than deriving the glass
                        // from its title's layout. Anchor the watched check and both title lines to the same
                        // finite tile even when the unclipped horizontal strip moves (#9013).
                        Color.clear.frame(width: 150, height: 54)
                            .glassOrFill(glass, fillColor, in: shape)
                            .overlay(alignment: .leading) {
                                title.frame(width: 150, height: 54, alignment: .leading)
                                    .clipped()
                            }
                            .overlay(alignment: .bottom) { progressLine }
                    } else {
                        title.frame(width: fill ? nil : tile ?? 150, height: compact ? 44 : 54, alignment: alignment)
                            .overlay(alignment: .bottom) { progressLine }
                            .frame(maxWidth: fill ? .infinity : nil, alignment: alignment)
                            .glassOrFill(glass, fillColor, in: shape)
                    }
                }
                .overlay(alignment: .topTrailing) { if saved?.status == .completed { DownloadedBadge() } }
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .id(episode.id)
        .accessibilityAddTraits(current ? .isSelected : [])
        .contextMenu {
            // The full name: the card shows a short label, or cuts a long name to one line, and in the All sheet too,
            // so a long drive filename had no place it could be read whole (#1721, #2907).
            if list || episodeLabels[episode.id] != nil || !compact { Text(episode.name) }
            WatchedMenuButtons(context: historyContext(episode), lastEpisode: isLastEpisode(episode))
            chooseQualityButton(episode)
            if saved == nil || saved?.status == .failed {
                Button(L10n.text("Cache"), menuIcon: "arrow.down.circle") {
                    DownloadLibrary.shared.download(DownloadSource(site: client.site, videoID: video.id, episode: episode),
                                                    title: video.name, poster: video.poster, posterHeaders: video.posterHeaders)
                }
            } else if let saved {
                Button(L10n.text(saved.status == .completed ? "Delete from Cache" : "Cancel Caching"), menuIcon: "trash", role: .destructive) {
                    DownloadLibrary.shared.remove([saved.id])
                }
            }
        }
    }

    /// `-qaAllEpisodes large`: All opens at full height (debug builds).
    private static var qaLargeAll: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "qaAllEpisodes") == "large"
        #else
        false
        #endif
    }

    private var allEpisodes: some View {
        let items = activeEpisodes
        let tile = compactTileWidth(items)
        let stills = sheetListOnly || showsCompactEpisodes ? [:] : watchStills(items)
        // A long series in pages of 50 or 100, opening at the one with the episode being watched (#1464).
        let pages = EpisodePages.pages(count: items.count)
        let current = currentEpisodeID.flatMap { id in items.firstIndex { $0.id == id } }
        let page = pages.isEmpty ? nil : min(episodePage ?? EpisodePages.openingPage(holding: current, reversed: reversesEpisodes, in: pages), pages.count - 1)
        let shown = page.map { Array(items[pages[$0]]) } ?? items
        // On iPhone and iPad every episode is a picture card of one height (#6279): long variety-show names wrapped to
        // uneven rows, and TMDB's stills sat beside plain cards. Lines of short names (第1集, 01) with no stills keep their
        // small tiles, which fit a long series on a screen.
        #if os(iOS)
        let cards = !showsCompactEpisodes && (showsEpisodeCovers || !stills.isEmpty || tile == nil)
        #else
        let cards = false
        #endif
        let pictures = !sheetListOnly && !showsCompactEpisodes && (cards || !stills.isEmpty || showsEpisodeCovers)
        let marks = watchMarks(items)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    watchLines
                    if let page {
                        EpisodePageTabs(pages: pages, selection: page, reversed: reversesEpisodes) { episodePage = $0 }
                            .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                            .padding(.horizontal, -16)
                    }
                    let columns = sheetListOnly ? [GridItem(.flexible(), alignment: .top)]
                        : [GridItem(.adaptive(minimum: pictures ? 160 : tile ?? 150), spacing: pictures ? 12 : 8, alignment: .top)]
                    LazyVGrid(columns: columns, spacing: pictures ? 14 : 8) {
                        ForEach(shownOrder(shown)) {
                            watchEpisodeCard($0, tile: tile, fill: true, info: stills[$0.id], overviews: TMDBEpisodeTile.hasOverviews(stills.values), pictures: pictures, card: cards, list: sheetListOnly,
                                             watch: marks.state($0.id)) { showsAllEpisodes = false }
                                .accessibilityIdentifier("episodes.sheet.item.\($0.id)")
                        }
                    }
                    .scrollTargetLayout()
                }
                .padding(16)
            }
            // At the episode playing or watched last, as the row on the page (#1173): a long series opened at episode 1.
            // Another page opens at its top.
            .modifier(OpensAtEpisode(currentEpisodeID, among: shown.lazy.map(\.id)))
            .id("\(page ?? -1)|\(sheetListOnly)")
            .navigationTitle(L10n.text("Episodes"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) { HStack(spacing: 4) {
                    episodeOrderButton
                    if !sheetListOnly && offersEpisodeCovers(items) { episodeCoverButton }
                    if !sheetListOnly && offersEpisodeFileNames(items) { episodeFileNameButton }
                    EpisodeSheetLayoutButton(listOnly: $sheetListOnly)
                } }
                #else
                ToolbarItem(placement: .automatic) { HStack(spacing: 4) {
                    episodeOrderButton
                    if !sheetListOnly && offersEpisodeCovers(items) { episodeCoverButton }
                    if !sheetListOnly && offersEpisodeFileNames(items) { episodeFileNameButton }
                    EpisodeSheetLayoutButton(listOnly: $sheetListOnly)
                } }
                #endif
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { showsAllEpisodes = false } }
            }
        }
        .environment(\.glassControls, true)
        .modifier(AppColorScheme(scheme: embed?.appColorScheme))
        #if os(iOS)
        .presentationDetents(Self.qaLargeAll ? [.large] : [.medium, .large])
        #else
        .frame(minWidth: 560, minHeight: 480)
        #endif
    }

}
#endif

#if !os(tvOS)
struct EpisodeDropdownLabel: View {
    let title: String
    /// The 44 pt tap room around the capsule. Off in a `Menu`'s label: iOS 27 stretches the label's glass to the whole
    /// label, which drew that capsule taller than the ones beside it (#1628). The menu takes the room outside instead.
    var tapRoom = true

    var body: some View {
        HStack(spacing: 3) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        #if os(macOS)
        .frame(minWidth: 76, minHeight: 32)
        #else
        .frame(minHeight: 32)
        #endif
        .glassOrFill(.regular.interactive(), Color.clear, in: Capsule())
        .frame(minHeight: tapRoom ? 44 : nil).contentShape(Rectangle())
    }
}
#endif

extension VideoDetailView {
    /// What Discover's headline Play starts (#6941, #4597): the episode `playControl` picks for the full
    /// page — watched last, or the next one once it is finished, else the active line's first.
    private var headlineEpisode: (episode: Episode, continues: Bool)? {
        guard let detail else { return nil }
        let continuation = watchHistory?.continuation(in: detail.episodes)
        guard let first = continuation ?? activeEpisodes.first ?? detail.episodes.first else { return nil }
        return (first, first.id == continuation?.id)
    }

    /// The headline offer's identity: a new season, line or episode re-offers it.
    private var headlineKey: String {
        let headline = headlineEpisode
        return "\(embed?.season ?? 0)|\(activeFlag)|\(headline?.episode.id ?? "")|\(headline?.continues ?? false)"
    }

    /// Discover's title page (`DetailEmbed`): the source's episodes in the page's own rows. An episode opens the player,
    /// as on iPad, and plays as on this page: history, resume, lines, quality and the source's sign-ins are the same.
    @ViewBuilder func embedded(_ embed: DetailEmbed) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(tvOS)
            tvEmbeddedEpisodes(embed)
            #else
            if detail != nil {
                watchEpisodes
            } else {
                embeddedHeading(embed)
            }
            #endif
            if detail == nil {
                if let error, !busy {
                    let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
                    ErrorState(title: L10n.text("Unable to load video details"),
                               message: shown.message,
                               details: shown.details, retry: { startRequest { await loadDetail() } })
                } else {
                    HStack(spacing: 8) {
                        ForEach(0..<4, id: \.self) { _ in SkeletonBlock(cornerRadius: 10).frame(width: 150, height: 54) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).clipped()
                    .accessibilityElement(children: .ignore).accessibilityLabel(L10n.text("Loading video details…"))
                }
            }
            if detail?.episodes.isEmpty != false {
                #if os(tvOS)
                embed.catalogFallback().padding(.horizontal, -DiscoverLayout.gutter)
                #else
                embed.catalogFallback().padding(.horizontal, -rowInset)
                #endif
            }
            playbackBanner
        }
        #if os(tvOS)
        .padding(.horizontal, DiscoverLayout.gutter)
        #else
        .padding(.horizontal, rowInset)
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
        // Its buttons are Liquid Glass, as on the watch page.
        .environment(\.glassControls, true)
        .task { if detail == nil { await loadDetail() } }
        // The title page's main button becomes Play once there is an episode to start (#6941, #4597).
        .onChange(of: headlineKey, initial: true) { _, _ in
            if let headline = headlineEpisode { embed.play.offer(owner: embedPlayOwner, continues: headline.continues) }
            else { embed.play.withdraw(owner: embedPlayOwner) }
        }
        .onChange(of: embed.play.requests) { _, _ in
            if let headline = headlineEpisode { startRequest { await play(headline.episode) } }
        }
        // Back from a page pushed over this one: the offer was withdrawn as it left, and the key has not
        // changed since, so offer it again.
        .onAppear {
            if let headline = headlineEpisode { embed.play.offer(owner: embedPlayOwner, continues: headline.continues) }
        }
        // The season is part of the id (#3312): sources list a show's seasons under the same video id, so
        // switching seasons changes embed.season but not detail?.id — without it the stills task never re-ran
        // and kept the previous season's stills while the episode names (from the reloaded source detail)
        // updated. `known` already keys by season and its tag guard makes redundant calls cheap, so this is
        // safe even when a source gives each season its own video id.
        .task(id: "\(detail?.id ?? "")-\(embed.season)") { await embeddedTMDB(embed) }
        // Changing season on a series kept as a whole moves to that season's line (#10089).
        .onChange(of: embed.season) { _, _ in
            if let flag = seasonFlag { preferenceChosenFlag = nil; selectedFlag = flag }
        }
        .onDisappear {
            requestTask?.cancel()
            embed.play.withdraw(owner: embedPlayOwner)
        }
        #if os(tvOS)
        .fullScreenCover(item: $bundleSignIn) { pending in
            CatPawSignInView(client: client, provider: pending.provider) { retryAfterSignIn() }
        }
        .fullScreenCover(item: $ownDriveSignIn) { drive in
            ownDriveSignInView(drive)
        }
        #else
        .sheet(isPresented: $showsAllEpisodes) { allEpisodes }
        #if os(iOS) || os(macOS)
        .sheet(isPresented: $showsConfigCenter, onDismiss: { Task { await store.refreshBundle(of: client.site, page: configCenterAddress()) } }) { ConfigCenterView { await configCenterAddress() } }
        #endif
        .sheet(item: $bundleSignIn) { pending in
            CatPawSignInView(client: client, provider: pending.provider) { retryAfterSignIn() }
        }
        .sheet(item: $ownDriveSignIn) { drive in
            ownDriveSignInView(drive)
        }
        #endif
        // The episode picker behind the heading's Cache button, as on the full page (#1777).
        .downloadPicker(isPresented: $choosingDownloads) {
            DownloadPicker(video: video, site: client.site, flag: activeFlag,
                           episodes: activeEpisodes) { count in
                guard count > 0 else { return }
                withAnimation(.smooth(duration: 0.2)) { queuedNotice = count }
                Task { try? await Task.sleep(for: .seconds(6)); withAnimation(.smooth(duration: 0.2)) { queuedNotice = nil } }
            }
            #if !os(tvOS)
            // The page's white text is inherited by the sheet, whose background follows the app: in light
            // mode the title and episodes were white on white (#7606). As All Episodes, the app's look back.
            .modifier(AppColorScheme(scheme: embed.appColorScheme))
            #endif
        }
        .overlay { qualityDialog }
        .onChange(of: choosingQuality) { _, open in if !open && !busy { loadingEpisode = nil } }
    }

    /// Which of the episode's qualities to play. On iPad, and on iPhone in landscape, the dialog is a popover that
    /// points at the view it hangs on: hung on the whole page, it sat against an edge of the screen, at the very
    /// bottom of an iPad in landscape and barely visible (#3068). It hangs on a point in the middle of the page instead.
    private var qualityDialog: some View {
        Color.clear.frame(width: 1, height: 1)
            .accessibilityHidden(true)
            .confirmationDialog(L10n.text("Choose quality"), isPresented: $choosingQuality, titleVisibility: .visible) {
                if let plan = pendingPlan, let episode = pendingEpisode {
                    ForEach(plan.choices) { choice in
                        Button(choice.name) { startRequest { await resolve(plan, choice: choice, episode: episode) } }
                    }
                }
            }
    }

    /// The video's title and its remarks or year as supplied by the selected source.
    private var embeddedSource: some View {
        Text([video.name, video.remarks.isEmpty ? video.year ?? "" : video.remarks]
            .filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            .accessibilityIdentifier("discover.sources.current")
    }

    #if os(tvOS)
    private func tvEmbeddedEpisodes(_ embed: DetailEmbed) -> some View {
        let items = activeEpisodes
        let metadata = tmdb.episodes(items, among: detail?.episodes ?? [])
        let overviews = TMDBEpisodeTile.hasOverviews(metadata.values)
        // A movie has no season for `embeddedTMDB` to load, so no stills: its tiles take the work's own landscape
        // backdrop, which the page already shows, instead of a bare plate.
        let backdrops = tmdb.episodeBackdrops.isEmpty ? [embed.work.backdrop].compactMap { $0 } : tmdb.episodeBackdrops
        let current = watchHistory?.context.episode(in: items)?.id
        let marks = watchMarks(items)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                if items.count > 1 {
                    episodeOrderButton(count: items.count)
                    if showsCompactEpisodes || offersEpisodeFileNames(items, titled: !metadata.isEmpty) { episodeFileNameButton }
                } else {
                    Text(L10n.text("Episodes")).font(.title3.weight(.semibold))
                }
                Spacer()
                Button(action: embed.changeSource) {
                    HStack(spacing: 8) {
                        Text(SourceLabel(client.site.name).parts.first ?? client.site.name).lineLimit(1)
                        Image(systemName: "chevron.down").accessibilityHidden(true)
                    }
                }
                .glassPill()
                .accessibilityHint(L10n.text("Change Source"))
                .accessibilityIdentifier("discover.sources.change")
                if let seasonControl = embed.seasonControl {
                    seasonControl
                } else if SeasonsButton.offered(for: video, episodes: items.count, site: client.site) {
                    SeasonsButton(video: video, client: client, shownName: followingLine(video.name), appColorScheme: embed.appColorScheme, play: playSeasonEpisode)
                }
                // Cache, as on the source's own page: the embed had no way to it (#1777).
                if detail?.episodes.isEmpty == false {
                    Button { choosingDownloads = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle").accessibilityHidden(true)
                            Text(L10n.text("Cache")).lineLimit(1)
                        }
                    }
                    .glassPill()
                    .accessibilityIdentifier("discover.sources.cache")
                }
            }
            .focusSection()
            embeddedSource
            flagPicker
            if !items.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: showsCompactEpisodes && items.count > 1 ? 16 : 32) {
                        ForEach(shownOrder(items)) { episode in
                            if showsCompactEpisodes, items.count > 1 {
                                Chip(title: episodeDistinguishableTitle(episode), selected: episode.id == loadingEpisode || episode.id == current,
                                     subtitle: episodeDetails[episode.id], read: marks.state(episode.id).isWatched,
                                     progress: marks.state(episode.id).progress) { startRequest { await play(episode) } }
                                    .accessibilityIdentifier("discover.sources.episode")
                            } else {
                            Button { startRequest { await play(episode) } } label: {
                                TMDBEpisodeTile(name: episodeTitle(episode), info: metadata[episode.id], detail: episodeDetails[episode.id],
                                                current: episode.id == current, loading: episode.id == loadingEpisode, width: 360,
                                                backdrops: backdrops, showsOverview: overviews, watch: marks.state(episode.id),
                                                source: episode.name)
                            }
                            .tmdbCardButton()
                            .accessibilityIdentifier("discover.sources.episode")
                            }
                        }
                    }
                    .padding(.vertical, 24)
                }
                .scrollClipDisabled()
                .focusSection()
            } else if let detail {
                noEpisodes(detail)
            }
        }
    }
    #endif

    /// Discover's page knows the work, so the stills come from its season this title names, without the matcher.
    /// A movie has no stills to show.
    private func embeddedTMDB(_ embed: DetailEmbed) async {
        guard embed.work.mediaType == .tv, let detail, !detail.episodes.isEmpty else { return }
        await tmdb.known(.tv, id: embed.work.id, season: embed.season)
    }
}

/// Discover's headline Play (#6941, #4597): the embedded episode list offers what it would play, and the
/// title page's main button asks for it, so a match the page already found is played instead of searched
/// for again. Playing itself stays in `VideoDetailView.play`, with its quality choice, sign-ins and resume.
/// One offer at a time: a source or season change replaces the embedded page, and the page leaving must
/// not withdraw its successor's offer, so each offer carries its page's token.
@MainActor @Observable final class DetailEmbedPlay {
    private(set) var canPlay = false
    private(set) var continues = false
    @ObservationIgnored private var owner: UUID?
    private(set) var requests = 0

    func offer(owner: UUID, continues: Bool) {
        self.owner = owner
        if !canPlay { canPlay = true }
        if self.continues != continues { self.continues = continues }
    }

    func withdraw(owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        if canPlay { canPlay = false }
        if continues { continues = false }
    }

    func play() { if canPlay { requests += 1 } }
}

/// What Discover's title page asks of the video page whose episodes it shows (`DiscoverSourceEpisodes`).
struct DetailEmbed {
    /// The title the page is about, so TMDB's stills need no lookup.
    let work: TMDBCatalog.Item
    let season: Int
    let seasonControl: AnyView?
    let catalogFallback: () -> AnyView
    /// Change Source in the episodes' heading.
    let changeSource: () -> Void
    /// The title page's headline Play, offered by this page's episodes (#6941, #4597).
    let play: DetailEmbedPlay
    /// The app's light or dark look. The page draws in its art's own (white text on dark art), and its sheets
    /// inherited that while their background follows the app: All Episodes went white on white at full height.
    let appColorScheme: ColorScheme
}

#if !os(tvOS)
/// A sheet from a page that forced its own light or dark look gets the app's back (`DetailEmbed.appColorScheme`).
/// `Color.primary`, not `.primary`: that is the inherited style's first level, the page's white.
struct AppColorScheme: ViewModifier {
    let scheme: ColorScheme?
    func body(content: Content) -> some View {
        if let scheme {
            content.foregroundStyle(Color.primary).environment(\.colorScheme, scheme).preferredColorScheme(scheme)
                #if os(macOS)
                .background { SheetWindowAppearance(scheme: scheme) }
                #endif
        } else {
            content
        }
    }
}

#if os(macOS)
/// The Mac sheet's own window in the app's look too. Over a page in a light look (bright art) the sheet window took
/// Aqua while its list drew dark, so the bottom bar with Done came out white in Dark Mode.
private struct SheetWindowAppearance: NSViewRepresentable {
    let scheme: ColorScheme
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.scheme = scheme }

    final class Probe: NSView {
        var scheme: ColorScheme = .light { didSet { apply() } }
        private var watch: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // SwiftUI sets the window's appearance again after this view is in it; it is put back each time.
            watch = window?.observe(\.appearance) { [weak self] _, _ in MainActor.assumeIsolated { self?.apply() } }
            apply()
        }

        private func apply() {
            guard let window else { return }
            let wanted: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
            if window.appearance?.name != wanted { window.appearance = NSAppearance(named: wanted) }
        }
    }
}
#endif

/// Opens a scroll view of episodes at one of them (#1173). `scrollTo` from the sheet's onAppear, or its first task,
/// came before the sheet had laid out its lazy grid and left it at the top. The position is this modifier's own
/// state, so scrolling redraws only it, not the page behind the sheet. It is set once the scroll view appears rather
/// than as the state's initial value: on iOS 17 an initial `scrollPosition(id:)` ran before the sheet's geometry and
/// navigation bar inset settled, shifting the padded grid 16 pt to the left until the viewer scrolled and tucking
/// the first row under the bar (#2203).
struct OpensAtEpisode: ViewModifier {
    let episode: Episode.ID?
    @State private var position: Episode.ID?
    /// Whether the sheet has finished opening at the playing episode. While the centre anchor stays active,
    /// every cell crossing the middle of a large grid is pulled back to centre, which shook the episode tiles
    /// sideways as the viewer dragged up and down a long drama (#2561). Once placed, plain tracking only
    /// observes which item is in view and stops re-aligning it.
    @State private var settled = false
    /// `shown`: the episodes in the list. Another group of a long series doesn't hold the one playing, and the list, sent to
    /// an episode it doesn't have, could stand empty (#11153): it opens at its top.
    init(_ episode: Episode.ID?, among shown: some Sequence<Episode.ID>) {
        self.episode = episode.flatMap { shown.contains($0) ? $0 : nil }
    }
    func body(content: Content) -> some View {
        content
            .scrollPosition(id: $position, anchor: settled ? nil : .center)
            .task {
                guard let episode else { return }
                position = episode
                // Let the lazy grid place the episode (setting it before layout left a long series at
                // episode 1, #1380) before handing scrolling back to plain tracking (#2561).
                try? await Task.sleep(nanoseconds: 350_000_000)
                settled = true
            }
    }
}

/// The watch page's episode row, kept at the episode playing. Its position is this modifier's own state: as the page's
/// it re-ran the whole page, every episode of the row included, for each episode scrolled past, and a row of thousands
/// (an audiobook's chapters) stuttered too much to use (#2099).
struct FollowsEpisode: ViewModifier {
    let episode: Episode.ID?
    @State private var position: Episode.ID?
    init(_ episode: Episode.ID?) { self.episode = episode; _position = State(initialValue: episode) }
    func body(content: Content) -> some View {
        content.scrollPosition(id: $position, anchor: .center)
            .onChange(of: episode) { _, id in if let id { withAnimation { position = id } } }
    }
}
#endif

#if os(iOS)
/// iPhone: a video's page is a watch page, its player at the top (`VideoDetailView`). Not on iPhone Duo's inner
/// display (regular both ways), which has an iPad's room.
enum WatchPage {
    // Play Automatically's keys are `PageAutoPlay`'s (TVCore), shared with the Mac and Apple TV (#6671).
    /// A video started on its page fills the screen at once.
    static let fullScreenKey = "watchPage.startsFullScreen"

    @MainActor static func applies(_ horizontal: UserInterfaceSizeClass?, _ vertical: UserInterfaceSizeClass?) -> Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !(horizontal == .regular && vertical == .regular)
    }

    /// Reads the live window scene's size classes directly: inside `onDisappear` after unfolding iPhone Duo, SwiftUI's
    /// `@Environment` on the removed view can still hold the outer display's compact size class (#1967, #1528, #2103).
    @MainActor static var isLargeDisplay: Bool {
        guard let traits = UIApplication.shared.appWindowScene?.traitCollection else { return false }
        return traits.horizontalSizeClass == .regular && traits.verticalSizeClass == .regular
    }

    /// iPhone Duo opened to its inner display, where the watch page gives way to the regular one. An iPad's display is
    /// large too, but its page keeps its own player.
    @MainActor static var unfolded: Bool { UIDevice.current.userInterfaceIdiom == .phone && isLargeDisplay }

    /// iPad, whose page is a watch page of its own (`VideoDetailView.padPage`). Not the iPad app on a Mac, whose page
    /// stays as the Mac app's.
    @MainActor static var playsOnPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && !ProcessInfo.processInfo.isiOSAppOnMac
    }
}

/// The page prints the title under its player; the bar over it only repeated it, on a line of its own under the tab bar.
private struct PadPageTitle: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), hidden { content.toolbar(removing: .title) } else { content }
    }
}

/// Round corners in the page; nothing cut in Full Screen, where the picture reaches past the safe area.
private struct PadPlayerShape: Shape {
    let fullScreen: Bool
    func path(in rect: CGRect) -> Path {
        fullScreen ? Path(rect.insetBy(dx: -500, dy: -500)) : Path(roundedRect: rect, cornerRadius: 16, style: .continuous)
    }
}

/// While an iPad page plays its video: iOS 26's swipe back from anywhere on the page is off, or sliding over the picture
/// to seek would leave the page. In Full Screen the edge's swipe is off as well, and the sidebar steps aside.
private struct PadPlayerHold: UIViewControllerRepresentable {
    let playing: Bool
    let fullScreen: Bool
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.hold(playing: playing, fullScreen: fullScreen) }
    static func dismantleUIViewController(_ controller: Controller, coordinator: Coordinator) { controller.hold(playing: false, fullScreen: false) }

    final class Controller: UIViewController {
        private var playing = false, fullScreen = false
        private weak var held: UINavigationController?
        private weak var tabs: UITabBarController?

        func hold(playing: Bool, fullScreen: Bool) {
            guard playing != self.playing || fullScreen != self.fullScreen else { return }
            self.playing = playing; self.fullScreen = fullScreen
            apply(playing: playing, fullScreen: fullScreen)
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply(playing: playing, fullScreen: fullScreen)
        }
        /// Back from another app the system opened the sidebar again, over the picture's left side (#10435): the picture
        /// narrows then, which lays this view out, and the sidebar steps aside again.
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard fullScreen else { return }
            // Not in the middle of the sidebar's own layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, fullScreen, viewIfLoaded?.window != nil else { return }
                UIView.performWithoutAnimation { self.apply(playing: self.playing, fullScreen: true) }
            }
        }
        /// The bar can come back as late as the end of the turn, after the last layout.
        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                guard let self, fullScreen, viewIfLoaded?.window != nil else { return }
                holdBar()
            }
        }
        /// iPadOS 18 lets the page's own hide go when the iPad turns, and the tab bar stayed over the picture until another
        /// episode was opened (#11791). iOS 17 has `HoldTabBarHidden` for it, and iOS 26 keeps the hide. Only hidden here: to
        /// SwiftUI the bar never came back, so it shows it again itself. Shown from here, the next page's hide did nothing (#9970).
        private func holdBar() {
            guard #available(iOS 18.0, *) else { return }
            if #available(iOS 26.0, *) { return }
            guard let bar = tabBarController, !bar.isTabBarHidden else { return }
            bar.setTabBarHidden(true, animated: false)
        }
        /// The next page gets the system's own swipes and the sidebar back.
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            apply(playing: false, fullScreen: false)
        }

        private func apply(playing: Bool, fullScreen: Bool) {
            if let stack = navigationController ?? held {
                held = stack
                stack.interactivePopGestureRecognizer?.isEnabled = !fullScreen
                if #available(iOS 26.0, *) { stack.interactiveContentPopGestureRecognizer?.isEnabled = !playing }
            }
            if fullScreen { holdBar() }
            guard #available(iOS 18.0, *) else { return }
            if fullScreen {
                guard let bar = tabs ?? tabBarController, bar.mode != .tabBar else { return }
                // Still owed from a Full Screen that ended in portrait: this one owes it now.
                let owed = bar.view.subviews.compactMap { $0 as? SidebarReturn }
                owed.forEach { $0.removeFromSuperview() }
                guard !owed.isEmpty || !bar.sidebar.isHidden else { return }
                tabs = bar
                AdaptableTabPlacement.sidebarSteppedAside = true
                bar.sidebar.isHidden = true
            } else if let bar = tabs {
                tabs = nil
                let owed = SidebarReturn(frame: bar.view.bounds)
                owed.tabs = bar
                bar.view.insertSubview(owed, at: 0)
                owed.setNeedsLayout()
            }
        }
    }

    /// Brings the sidebar back after Full Screen, once there is room beside it: in portrait it would open over the page,
    /// so it waits there for the iPad to be turned, even after the page is left.
    @available(iOS 18.0, *)
    private final class SidebarReturn: UIView {
        weak var tabs: UITabBarController?
        override init(frame: CGRect) {
            super.init(frame: frame)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > bounds.height else { return }
            // Not in the middle of the turn's own layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, superview != nil, bounds.width > bounds.height else { return }
                removeFromSuperview()
                AdaptableTabPlacement.sidebarSteppedAside = false
                tabs?.sidebar.isHidden = false
            }
        }
    }
}

/// A swipe from the left edge goes back, as on any pushed page: hiding the navigation bar turns that gesture off.
/// It also comes before the picture's slide-to-seek and the episode row's scrolling, which would otherwise take a
/// swipe that starts at the edge. On iOS 26 a swipe to the right from anywhere under the picture goes back too, as
/// on the pages that keep their bar (#801).
/// Before iOS 17.4 the swipe goes back as the page's Back button does, without following the finger: there, after
/// the system's swipe left a page whose bar is hidden, the next page pushed never came in and the app stood still
/// until it was sent to the background (#1209, #1144).
struct EdgeSwipeBack: UIViewControllerRepresentable {
    /// Off in Full Screen, where the swipe would leave the page.
    var enabled: Bool
    /// The player at the top of the page. A swipe that starts on it belongs to the picture (slide to seek, the
    /// progress bar) unless it starts at the edge.
    var pictureHeight: CGFloat = 0
    /// The page's Back, for the swipe before iOS 17.4.
    var goBack: @MainActor () -> Void = {}

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.enabled = enabled; controller.pictureHeight = pictureHeight; controller.goBack = goBack
    }

    /// The system's swipe back, which follows the finger, leaves the navigation stack working after it pops a page
    /// with a hidden bar from iOS 17.4 on. On iOS 17.2 nothing pushed after it came in (simulator, 2026-11-17).
    static var followsFinger: Bool {
        if #available(iOS 17.4, *) { true } else { false }
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var enabled = true
        var pictureHeight: CGFloat = 0
        var goBack: @MainActor () -> Void = {}
        /// Before iOS 17.4: a swipe from the left edge, which calls `goBack` when let go far or fast enough.
        private var edgeSwipe: UIScreenEdgePanGestureRecognizer?
        private weak var recognizer: UIGestureRecognizer?
        private weak var previous: UIGestureRecognizerDelegate?
        /// iOS 26's swipe from anywhere on the page, which a hidden bar turns off as it does the edge's.
        private weak var content: UIGestureRecognizer?
        private weak var previousContent: UIGestureRecognizerDelegate?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // Pushed from a search field still active (after Search was pressed), the bar the page hides stayed, and
            // its Back showed over the page's own.
            if navigationController?.isNavigationBarHidden == false { navigationController?.setNavigationBarHidden(true, animated: animated) }
            NotificationCenter.default.addObserver(self, selector: #selector(keepBarHidden), name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        /// Back in the app from Picture in Picture, iOS 18 showed the bar this page hides: its Back sat over the picture and
        /// pushed the danmaku and the controls down (#11118). The bar changes the page's safe area, which tells of it.
        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            keepBarHidden()
        }

        private var hidAgain = Date.distantPast
        @objc private func keepBarHidden() {
            // After the update that showed it, and only for the page on top: the bar of a page going over this one is that page's.
            DispatchQueue.main.async { [weak self] in
                guard let self, viewIfLoaded?.window != nil, let stack = navigationController, !stack.isNavigationBarHidden,
                      stack.transitionCoordinator == nil, let top = stack.topViewController,
                      sequence(first: self as UIViewController, next: \.parent).contains(where: { $0 === top }),
                      Date().timeIntervalSince(hidAgain) > 0.5 else { return }
                hidAgain = Date()
                Diagnostics.shared.record(.info, "player", "watch page's navigation bar was shown; hidden again")
                stack.setNavigationBarHidden(true, animated: false)
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // A page with a zoom transition (CoverZoom.swift) owns its own interactive dismiss gesture;
            // re-enabling the stack's slide-pop recognizers on top of it causes the two to fight (#10693).
            if #available(iOS 18, *), navigationController?.topViewController?.preferredTransition != nil { return }
            guard EdgeSwipeBack.followsFinger else {
                if edgeSwipe == nil, let stack = navigationController?.view {
                    let swipe = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwiped(_:)))
                    swipe.edges = .left; swipe.delegate = self
                    stack.addGestureRecognizer(swipe); edgeSwipe = swipe
                }
                return
            }
            // Again after a swipe that was let go halfway, which brings the page back.
            if let pop = navigationController?.interactivePopGestureRecognizer, pop.delegate !== self {
                recognizer = pop; previous = pop.delegate
                pop.delegate = self; pop.isEnabled = true
            }
            if #available(iOS 26.0, *), let pop = navigationController?.interactiveContentPopGestureRecognizer, pop.delegate !== self {
                content = pop; previousContent = pop.delegate
                pop.delegate = self; pop.isEnabled = true
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
            revealBarBesidePage()
            if let edgeSwipe { edgeSwipe.view?.removeGestureRecognizer(edgeSwipe); self.edgeSwipe = nil }
            // The swipe already under way goes on; other pages get the system's own rules back.
            if let recognizer, recognizer.delegate === self { recognizer.delegate = previous }
            if let content, content.delegate === self { content.delegate = previousContent }
        }

        /// Going back to a page with a navigation bar, UIKit shows that page's bar at once, at its full width, over this
        /// page while it slides away: its Back, title and search field sat on the picture during a swipe back (#3671).
        /// A mask that follows this page's edge, frame by frame, shows the bar only beside it.
        private var barMask: CADisplayLink?
        private weak var leaving: UIView?
        /// The stack's bar, kept: a page on its way out may no longer reach its navigation controller.
        private weak var maskedBar: UINavigationBar?
        private func revealBarBesidePage() {
            guard let stack = navigationController, let coordinator = transitionCoordinator,
                  let from = coordinator.viewController(forKey: .from), !stack.viewControllers.contains(from),
                  let to = coordinator.viewController(forKey: .to), stack.viewControllers.last === to else { return }
            // A page that grew out of its cover shrinks back into it (CoverZoom.swift), and its own view stays where it is
            // while the system moves a picture of it: a mask beside it hid the whole bar until the animation had come to
            // rest, and at times for seconds after (#9274). Keep the bar masked only while the finger drags so the
            // previous page's navigation bar and search field do not float over the video (#10693), then clear the mask
            // as soon as the finger lets go.
            if #available(iOS 18, *), from.preferredTransition != nil {
                guard coordinator.isInteractive else { return }
                let bar = stack.navigationBar
                // UIKit's own bar transition overwrites `alpha`/`isHidden`; a zero-size mask stays intact while dragging
                // and is cleared the moment the finger lets go, avoiding the delayed reappear of #9274.
                let mask = UIView()
                mask.backgroundColor = .black
                bar.mask = mask
                coordinator.notifyWhenInteractionChanges { [weak bar, weak mask] context in
                    guard !context.isInteractive, !context.isCancelled, let bar, bar.mask === mask else { return }
                    bar.mask = nil
                }
                coordinator.animate(alongsideTransition: nil) { [weak bar, weak mask] _ in
                    if let bar, bar.mask === mask { bar.mask = nil }
                }
                return
            }
            let bar = stack.navigationBar
            let mask = UIView()
            mask.backgroundColor = .black
            bar.mask = mask
            maskedBar = bar
            leaving = from.view
            barMask?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(followPage))
            link.add(to: .main, forMode: .common)
            barMask = link
            followPage()
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.barMask?.invalidate(); self?.barMask = nil
                if bar.mask === mask { bar.mask = nil }
            }
        }

        @objc private func followPage() {
            guard let bar = maskedBar, let mask = bar.mask, let page = leaving else { return }
            // Where the page is on screen now, mid-animation (presentation layers); the bar shows only beside it.
            let shown = page.layer.presentation() ?? page.layer
            let edge = shown.convert(shown.bounds, to: bar.layer.presentation() ?? bar.layer)
            // Tall enough for the bar's search field and the strip it draws under the status bar.
            let top = -bar.frame.minY, height = bar.frame.minY + bar.bounds.height + 200
            if bar.effectiveUserInterfaceLayoutDirection == .rightToLeft {
                mask.frame = CGRect(x: edge.maxX, y: top, width: max(0, bar.bounds.width - edge.maxX), height: height)
            } else {
                mask.frame = CGRect(x: 0, y: top, width: max(0, edge.minX), height: height)
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enabled, (navigationController?.viewControllers.count ?? 0) > 1 else { return false }
            return gestureRecognizer !== content || contentSwipeGoesBack(gestureRecognizer)
        }

        @objc private func edgeSwiped(_ swipe: UIScreenEdgePanGestureRecognizer) {
            guard swipe.state == .ended, let view = swipe.view else { return }
            let distance = swipe.translation(in: view).x, speed = swipe.velocity(in: view).x
            if distance > 80 || (distance > 20 && speed > 400) { goBack() }
        }

        /// A swipe from anywhere goes back when it heads right, starts under the picture, and isn't on a row that
        /// scrolls sideways (the episodes, the cast) or on a view with a pan of its own.
        private func contentSwipeGoesBack(_ swipe: UIGestureRecognizer) -> Bool {
            guard let window = view.window else { return false }
            if let pan = swipe as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: window)
                guard velocity.x >= abs(velocity.y) else { return false }
            }
            let point = swipe.location(in: window)
            guard point.y > window.safeAreaInsets.top + pictureHeight else { return false }
            var hit = window.hitTest(point, with: nil)
            while let current = hit, current !== navigationController?.view {
                if let scroll = current as? UIScrollView {
                    if scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                } else if current.gestureRecognizers?.contains(where: { $0 is UIPanGestureRecognizer && $0.isEnabled }) == true {
                    return false
                }
                hit = current.superview
            }
            return true
        }

        /// Only the edge's swipe comes first; the one from anywhere must not hold up the page's own scrolling.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            enabled && (gestureRecognizer === recognizer || gestureRecognizer === edgeSwipe) && other is UIPanGestureRecognizer
        }
    }
}

/// Holds down the tab bar a page has hidden, at the bar's own controller. The watch page hides the bar with a
/// toolbar modifier, but iOS 17 and 18 let a pushed page's hide go when the scene turns: turning the phone
/// sideways for Full Screen (the page's own `PlayerOrientation` request) brought the main tab bar back over the
/// picture, and it stayed after turning upright again (#2941). The toolbar modifier stays: it is what lifts the
/// page's safe area above where the bar sits. The flag is what the turn cannot undo; the bar is handed back when
/// the page goes.
struct HoldTabBarHidden: UIViewControllerRepresentable {
    var usesPresentingTabBar = false
    /// The bar goes while the page is on screen (the iPad's Full Screen), so its strip is handed to the page as well.
    var givesStripToPage = false

    func makeUIViewController(context: Context) -> Controller {
        Controller(usesPresentingTabBar: usesPresentingTabBar, givesStripToPage: givesStripToPage)
    }
    func updateUIViewController(_ controller: Controller, context: Context) {}
    static func dismantleUIViewController(_ controller: Controller, coordinator: Coordinator) {
        controller.handBack()
        controller.showBarLeftHidden()
    }

    final class Controller: UIViewController {
        private let usesPresentingTabBar: Bool
        private let givesStripToPage: Bool

        init(usesPresentingTabBar: Bool, givesStripToPage: Bool) {
            self.usesPresentingTabBar = usesPresentingTabBar
            self.givesStripToPage = givesStripToPage
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// The bar this page hid itself, weak: the page comes and goes, the tab controller stays. A bar SwiftUI hid
        /// is never handed back from here, so the next page's own hide stands.
        private weak var bar: UITabBar?
        /// The page is on its way out: a layout during that must not take down the bar just handed back (#10988).
        private var leaving = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            leaving = false
            if let tabs = tabBarController { leftTabs = tabs }
            if let stack = navigationController { leftStack = stack }
            // Not while a finger drags the page back into view: it may let go, and the page on top keep its bar.
            if #available(iOS 26, *), transitionCoordinator?.isInteractive != true { hideBarShownEarly() }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            hold()
            if #available(iOS 26, *) { hideBarShownEarly() }
        }

        /// `showBarAsPageShrinks` shows the bar before SwiftUI does. When another page opens before SwiftUI has caught up,
        /// its hide goes from hidden to hidden for SwiftUI, which does nothing, and the bar stayed over the player (#9970).
        @available(iOS 26, *) private func hideBarShownEarly() {
            guard let tabs = tabBarController, !tabs.isTabBarHidden, let stack = navigationController, let page = stack.viewControllers.last,
                  Self.holdsBar(page) else { return }
            tabs.setTabBarHidden(true, animated: true)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            // A turn shows the bar again before SwiftUI notices; every layout holds it down.
            hold()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            handBack()
            if let tabs = tabBarController { leftTabs = tabs }
            if let stack = navigationController { leftStack = stack }
            if #available(iOS 26, *) { showBarAsPageShrinks() }
        }

        /// A page that grew out of its cover (CoverZoom.swift) shrinks back into it, and SwiftUI shows the tab bar again only
        /// once that animation has come to rest: the page behind stood without its bar for two or three seconds (#9655).
        /// The bar comes in as the page starts to shrink, or as the finger lets it go; a page that stays hides it again.
        @available(iOS 26, *) private func showBarAsPageShrinks() {
            guard let tabs = tabBarController, tabs.isTabBarHidden, let stack = navigationController, let coordinator = transitionCoordinator,
                  let from = coordinator.viewController(forKey: .from), from.preferredTransition != nil, !stack.viewControllers.contains(from),
                  let to = coordinator.viewController(forKey: .to), stack.viewControllers.last === to, !Self.holdsBar(to) else { return }
            if coordinator.isInteractive {
                coordinator.notifyWhenInteractionChanges { [weak tabs] context in
                    if !context.isInteractive, !context.isCancelled { tabs?.setTabBarHidden(false, animated: true) }
                }
            } else {
                tabs.setTabBarHidden(false, animated: true)
            }
            coordinator.animate(alongsideTransition: nil) { [weak tabs, weak stack, weak to] context in
                if context.isCancelled {
                    tabs?.setTabBarHidden(true, animated: false)
                } else {
                    DispatchQueue.main.async { Self.restoreBarIfNeeded(tabs: tabs, stack: stack, page: to) }
                }
            }
        }

        private weak var leftTabs: UITabBarController?
        private weak var leftStack: UINavigationController?

        /// Gone back from before it had finished opening or loading, the page's hide could land after it had left: SwiftUI's own
        /// on iOS 26, where the zoom back can take three seconds, and `hold()` on a last layout before it. The page behind then
        /// stayed without its bar until another was opened (#10355, #10937, #10988). Looked at again until everything has settled.
        /// Only for the page that was behind: one opened meanwhile may hide the bar itself.
        func showBarLeftHidden() {
            guard let tabs = leftTabs, let stack = leftStack, let page = stack.topViewController else { return }
            leftTabs = nil; leftStack = nil
            for wait in [0.1, 0.5, 1.0, 1.8, 2.8, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak tabs, weak stack, weak page] in
                    Self.restoreBarIfNeeded(tabs: tabs, stack: stack, page: page)
                }
            }
        }

        fileprivate static func restoreBarIfNeeded(tabs: UITabBarController?, stack: UINavigationController?, page: UIViewController?) {
            guard let tabs, let stack, let page, stack.viewIfLoaded?.window != nil,
                  stack.topViewController === page, !holdsBar(page) else { return }
            if let coordinator = stack.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak tabs, weak stack, weak page] _ in
                    DispatchQueue.main.async { restoreBarIfNeeded(tabs: tabs, stack: stack, page: page) }
                }
                return
            }
            if #available(iOS 26, *) {
                if tabs.isTabBarHidden { tabs.setTabBarHidden(false, animated: true) }
                return
            }
            if tabs.tabBar.isHidden { tabs.tabBar.isHidden = false }
            // iOS 18 hides it through the controller, apart from the view's own flag: that hide stayed after a video turned to
            // full screen and back, until the page's colours changed (#11920).
            if #available(iOS 18, *), tabs.isTabBarHidden { tabs.setTabBarHidden(false, animated: true) }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            showBarLeftHidden()
        }

        /// Whether a page hides the bar too: another watch page, gone back to from one opened on it.
        private static func holdsBar(_ page: UIViewController) -> Bool {
            page is Controller || page.children.contains(where: holdsBar)
        }

        private func hold() {
            // Seen on iOS 18 (#2941). iOS 26's floating tab bar keeps the toolbar hide through a turn, and its own
            // hiding must not be fought with the flag.
            if #available(iOS 26, *) { return }
            guard !leaving, let tabs = tabBarController ?? presentingTabBarController, !tabs.tabBar.isHidden else { return }
            bar = tabs.tabBar
            tabs.tabBar.isHidden = true
            if givesStripToPage { giveStrip(to: tabs.selectedViewController) }
        }

        /// SwiftUI keeps the bar's strip out of the page's safe area until something else changes it, such as a turn: the
        /// player's controls stood a bar's height too high. Moving the insets there and back has it look again. Not
        /// during the layout pass this is called from, nor while the phone turns (#10184).
        private func giveStrip(to page: UIViewController?) {
            // Held until it is done: the player's page is gone by then when it hands the bar back.
            DispatchQueue.main.async { [self, weak page] in
                guard let page else { return }
                if let turn = page.transitionCoordinator {
                    turn.animate(alongsideTransition: nil) { _ in self.giveStrip(to: page) }
                    return
                }
                let insets = page.additionalSafeAreaInsets
                page.additionalSafeAreaInsets.bottom += 1
                page.view.layoutIfNeeded()
                page.additionalSafeAreaInsets = insets
            }
        }

        private var presentingTabBarController: UITabBarController? {
            guard usesPresentingTabBar, let presenter = presentingViewController else { return nil }
            // SwiftUI presents the root cover from a hosting controller with the main tabs below it.
            return presenter.tabBarController ?? findTabBarController(in: presenter)
        }

        private func findTabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            return controller.children.lazy.compactMap { self.findTabBarController(in: $0) }.first
        }

        /// Other pages get their bar back.
        func handBack() {
            leaving = true
            if let bar, bar.isHidden {
                bar.isHidden = false
                // The page under the full-screen player kept the room it had without the bar: the music bar came back
                // behind the tab bar and stayed there (#11369).
                if usesPresentingTabBar { giveStrip(to: (bar.delegate as? UITabBarController)?.selectedViewController) }
            }
            bar = nil
        }
    }
}

/// At a tab's first page: the tab bar is there whenever that page is. A watch page that closed while another tab was on
/// screen could leave its hide behind, as `showBarLeftHidden` only looks at a stack that is on screen: back on the tab, its
/// first page stood without the bar and there was no way to another tab (#11642). The same page pushed inside More is
/// not its stack's first page, and coming back from the Home screen appears no page at all, so neither was looked at
/// again: on iOS 17 the bar stayed gone after a title page and after returning to the app, until a relaunch
/// (#11966, #11965).
struct KeepTabBarAtRoot: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(checkSoon), name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            checkSoon()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        @objc private func checkSoon() {
            guard UIDevice.current.userInterfaceIdiom == .phone else { return }
            for wait in [0.1, 0.5, 1.0, 1.8] {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, self.viewIfLoaded?.window != nil, let stack = self.navigationController,
                          let top = stack.topViewController,
                          sequence(first: self as UIViewController, next: \.parent).contains(where: { $0 === top }) else { return }
                    HoldTabBarHidden.Controller.restoreBarIfNeeded(tabs: self.tabBarController, stack: stack, page: top)
                    // Before iOS 26 the hide can also leave the bar faded or slid away with `isHidden` already
                    // cleared, which the restore above does not undo. This page keeps its bar, so neither stands.
                    if #unavailable(iOS 26), let bar = self.tabBarController?.tabBar {
                        if bar.alpha < 1 { bar.alpha = 1 }
                        if bar.transform != .identity { bar.transform = .identity }
                    }
                }
            }
        }
    }
}
#endif

extension View {
    /// The first page of a tab's stack (`KeepTabBarAtRoot`).
    @ViewBuilder func keepsTabBar() -> some View {
        #if os(iOS)
        background { KeepTabBarAtRoot().frame(width: 0, height: 0).accessibilityHidden(true) }
        #else
        self
        #endif
    }
}

extension PlaybackHistoryEntry {
    /// The watched title as a list card, to open its page with.
    var listVideo: Video {
        Video(id: context.videoID, name: context.videoName, poster: context.poster, posterHeaders: context.posterHeaders ?? [:], year: context.year)
    }
}

private struct PlaybackIssue {
    let episode: Episode
    let message: String
    /// A sign-in the source's CatPawOpen bundle runs itself (`CatPawSignIn.provider(for:)`).
    var signIn: String? = nil
    /// The app's own sign-in for a drive whose login expired, for sources whose plugin has no sign-in of its own (#3514).
    var ownSignIn: CloudProvider? = nil
}

private struct BundleSignIn: Identifiable {
    let provider: String
    var id: String { provider }
}

/// Cloud drives a line plays from, to start a video on a line that can play now.
enum CloudDrive {
    /// Xunlei's sign-in is only for CatPawOpen bundles, which say when it is missing; other sources play their Xunlei
    /// lines without it, so those lines are never held back for it.
    case quark, uc, xunlei
    /// FTY names its lines after drive nicknames: 夸父 is Quark, 优汐 is UC.
    init?(flag: String) {
        let text = flag.lowercased()
        if text.contains("夸克") || text.contains("夸父") || text.contains("quark") { self = .quark }
        else if text.hasPrefix("uc") || text.contains("uc网盘") || text.contains("优汐") { self = .uc }
        else if text.contains("迅雷") || text.contains("xunlei") { self = .xunlei }
        else { return nil }
    }
    /// Lines from drives that sign in through the plugin's own QR code (FTY's 嘟嘟 is Baidu, 阿狸 is
    /// Aliyun). They ask for a scan the first time, so they never start a title on their own.
    static func withoutSignIn(_ flag: String) -> Bool {
        let text = flag.lowercased()
        return ["嘟嘟", "百度", "度盘", "baidu", "阿狸", "阿里", "aliyun"].contains { text.contains($0) }
    }
    /// Whether a line can play automatically without popping up a drive sign-in screen.
    static func canAutoPlay(_ flag: String, accounts: CloudDriveAccounts? = nil) -> Bool {
        if withoutSignIn(flag) { return false }
        guard let drive = CloudDrive(flag: flag), drive != .xunlei else { return true }
        let loaded = accounts ?? (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        let cookie = drive == .quark ? loaded.quarkCookie : loaded.ucCookie
        return !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// For a line picked by an explicit default, only start playback automatically when the ordinary checks can
    /// determine that it doesn't need a sign-in. Plugin-owned accounts (Baidu / Aliyun / 115 / Xunlei) remain manual.
    static func canAutoPlayPreferred(_ preferred: PreferredCloudLine) -> Bool {
        switch preferred {
        case .baidu, .aliyun, .pan115, .xunlei, .pan123, .tianyi, .mobile, .guangya: false
        case .quark: canAutoPlay("夸克")
        case .uc: canAutoPlay("UC")
        case .automatic: true
        }
    }
    /// The first line that can play now: not from a drive without a sign-in, nor one without the app's sign-in.
    /// Those lines still play when chosen: their plugin asks for the account with its own code.
    static func preferredFlag(_ flags: [String]) -> String? {
        let accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        return flags.first { canAutoPlay($0, accounts: accounts) }
    }
}

/// A full-width episode row for the optional list views. The source's actual name wraps rather than
/// substituting the compact label; file metadata and watched/download state stay visible.
struct FullEpisodeListLabel: View {
    let name: String
    let detail: EpisodeFileInfo.Detail?
    let current: Bool
    let loading: Bool
    let download: DownloadItem?
    let watch: EpisodeWatchState

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: name).font(.subheadline.weight(current || loading ? .semibold : .regular))
                .multilineTextAlignment(.leading)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                .opacity(watch.isWatched && !current ? 0.6 : 1)
            HStack(spacing: 8) {
                if loading { ProgressView().appControlSize(.small) }
                else if watch.isWatched { WatchedCheck() }
                if let detail { EpisodeFileDetail(detail: detail) }
                if let download { DownloadState(item: download) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .overlay(alignment: .bottom) {
            if let progress = watch.progress {
                EpisodeProgressLine(progress: progress).padding(.horizontal, 12).padding(.bottom, 3)
            }
        }
        .background(Color.primary.opacity(current || loading ? 0.12 : 0.04), in: shape)
        .contentShape(shape)
    }
}

/// Episode names often lead with a size tag ("[1.18GB] S01E41.mkv"); show it as trailing detail.
struct EpisodeRow: View {
    let name: String
    /// The episode's short label (第1集), shown in place of the name; the size tag stays as detail.
    var label: String? = nil
    /// Resolution and size from the file name (4K · 5.2G), or its media badges, shown in place of the size tag.
    var file: EpisodeFileInfo.Detail? = nil
    /// The episode playing (else the one watched last): read as the current one, like a loading one (#2572).
    var current = false
    let loading: Bool
    var download: DownloadItem? = nil
    /// Watched, or how far it got (#7263): a checkmark for the play symbol and a dimmed name, or a line along the foot.
    var watch: EpisodeWatchState = .unwatched
    let action: () -> Void
    @State private var hovering = false
    static func split(_ name: String) -> (title: String, detail: String?) {
        // Most names have no bracket in front, and a page of a long series asks for hundreds of them each time it draws:
        // the pattern alone held the main thread (214fd5d53dea).
        guard name.first(where: { !$0.isWhitespace }) == "[" else { return (name, nil) }
        if let match = name.firstMatch(of: /^\s*\[([^\]]+)\]\s*(.+)$/) { return (String(match.2), String(match.1)) }
        return (name, nil)
    }
    static func title(_ name: String) -> String { split(name).title }
    /// Row type and height per platform: a Mac list size is unreadable from a sofa.
    private static var metrics: (text: CGFloat, icon: CGFloat, height: CGFloat, inset: CGFloat) {
        #if os(tvOS)
        (28, 18, 42, 0) // GlassRowStyle adds its own padding and focus glass
        #elseif os(iOS)
        (15, 11, 44, 14)
        #else
        (13, 10, 36, 12)
        #endif
    }
    private var parts: (title: String, detail: String?) {
        let parts = Self.split(name)
        return (label ?? parts.title, file.flatMap { $0.badges.isEmpty ? $0.text : $0.size } ?? parts.detail)
    }
    var body: some View {
        let parts = parts
        let button = Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    if loading { ProgressView().appControlSize(.mini) }
                    else if watch.isWatched && !hovering { Image(systemName: "checkmark").font(.system(size: Self.metrics.icon, weight: .bold)).foregroundStyle(.secondary) }
                    else { Image(systemName: "play.fill").font(.system(size: Self.metrics.icon)).foregroundStyle(hovering ? .primary : .tertiary) }
                }
                .frame(width: Self.metrics.icon + 6)
                // The name first, then the badges, then the gap: the badges give way from the end rather than squeeze
                // the name ("Episo / de 2"), and the spacer does not take half of what is left from them.
                // One line, truncated in the middle: which episode it is sits at the end of a file name
                // (第3期上, E05), where two lines of tail truncation cut it off (#5283).
                Text(parts.title).font(.system(size: Self.metrics.text, weight: loading || current ? .semibold : .medium))
                    .lineLimit(1).truncationMode(.middle).multilineTextAlignment(.leading).layoutPriority(2)
                    .opacity(watch.isWatched && !current ? 0.6 : 1)
                // No minimum of its own: the row's spacing already parts the name from the rest, and the 8 points it held
                // were what a 4K badge lacked in Apple TV's five-column grid.
                Spacer(minLength: 0)
                if let badges = file?.badges, !badges.isEmpty {
                    // Badges and size closer together than the row's parts: Apple TV's five-column grid has little room.
                    HStack(spacing: 6) {
                        MediaBadgeRow(badges: badges, size: MediaBadgeMetrics.row, limit: MediaBadgeMetrics.episodeLimit)
                        // Whole: the badges give way, not the size.
                        if let detail = parts.detail {
                            Text(detail).font(.caption).monospacedDigit().lineLimit(1).fixedSize()
                        }
                    }
                    .foregroundStyle(.secondary).layoutPriority(1)
                } else if let detail = parts.detail {
                    // A size keeps its room beside a long name, which left it one digit (#10924); a long note gives way.
                    Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        .fixedSize(horizontal: detail.count < 16, vertical: false)
                }
                if let download { DownloadState(item: download) }
            }
            .padding(.horizontal, Self.metrics.inset).frame(minHeight: Self.metrics.height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                if let progress = watch.progress { EpisodeProgressLine(progress: progress).padding(.horizontal, max(Self.metrics.inset, 6)).padding(.bottom, 3) }
            }
            #if !os(tvOS)
            .background(Color.primary.opacity(loading || current ? 0.12 : (hovering ? 0.08 : 0.04)),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            #endif
            .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        #if os(tvOS)
        button.glassRow()
        #else
        button.buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.smooth(duration: 0.15), value: hovering)
        #endif
    }
}

private struct DownloadLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly { configuration.icon } else { HStack(spacing: 6) { configuration.icon; configuration.title } }
    }
}

/// Gives its one subview at least `minHeight`, even in a scroll view, where `frame(minHeight:)`
/// leaves the content at its ideal height and spacers inside it never grow.
private struct MinHeightLayout: SwiftUI.Layout {
    var minHeight: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: max(size.height, minHeight))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    /// The page's title bar, or none where the page sets its title itself.
    @ViewBuilder func screenTitle(_ title: String, shown: Bool) -> some View {
        #if os(tvOS)
        if shown { screenTitle(title) } else { toolbar(.hidden, for: .navigationBar) }
        #elseif os(macOS)
        // The Mac's pages that set their own title name the window themselves (the video page once past its hero).
        if shown { screenTitle(title) } else { self }
        #else
        screenTitle(title)
        #endif
    }
}

#if os(tvOS)
extension VideoDetailView {
    /// Apple TV's page for a Bilibili video (#256): the page's own Play, parts and notices inside BilibiliTVVideoPage.
    var bilibiliTVPage: some View {
        let current = currentVideo()
        return BilibiliTVVideoPage(
            bvid: video.id, title: detail?.name ?? video.name, cover: current.poster, coverHeaders: current.posterHeaders,
            synopsis: detail.map(synopsisText) ?? "", creator: bilibiliCreator, client: client,
            saved: store.favorites.contains(videoFavorite()), toggleSaved: { store.favorites.toggle(videoFavorite()) },
            download: { choosingDownloads = true }, together: bilibiliTogether, hasParts: activeEpisodes.count > 1
        ) {
            bilibiliTVPlay
        } parts: {
            episodePanel
        } status: {
            playbackBanner
        }
    }

    /// Apple TV's page for every other video, in the Bilibili page's language (Discover's title page): TMDB's backdrop, or
    /// the cover, across the whole screen; over it the logo or title, the facts, Play with Download and Favorite under it
    /// and the synopsis beside them; then the episodes, the people, facts and related titles over the frosted picture.
    var tvDetailPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 60) {
                    tvDetailHero.id("hero")
                    VStack(alignment: .leading, spacing: 44) {
                        sourceExtras
                        episodePanel.id("episodes")
                        sourceRelated
                        tmdbExtras
                    }
                    .padding(.horizontal, TVDetailMetrics.gutter)
                }
                .padding(.bottom, 90)
            }
            .scrollClipDisabled()
            .modifier(DiscoverTVScrolled(scrolled: $tvScrolled))
            .background {
                if let backdrop = tmdb.details?.backdrop {
                    TVCoverBackdrop(url: backdrop, headers: [:], frosted: tvScrolled)
                } else {
                    TVCoverBackdrop(url: video.poster, headers: video.posterHeaders, frosted: tvScrolled)
                }
            }
            .ignoresSafeArea()
            .foregroundStyle(.white).preferredColorScheme(.dark)
            .animation(.smooth(duration: 0.45), value: tmdb.details)
            .animation(.smooth(duration: 0.3), value: tmdb.phase)
            // Coming back up from the rows, the hero comes back whole, not just as far as the focused button.
            .onChange(of: playFocused || tvHeroFocus != nil) { _, inHero in
                if inHero { withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("hero", anchor: .top) } }
            }
            .fullScreenCover(isPresented: $showsTVSynopsis) { tvSynopsisScreen }
            #if DEBUG
            // `-qaTVScroll episodes`: the page scrolled down to its episodes once they are in, for screenshots of the rows
            // under the hero without a remote.
            .task(id: detail != nil) {
                guard detail != nil, UserDefaults.standard.string(forKey: "qaTVScroll") == "episodes" else { return }
                try? await Task.sleep(for: .seconds(1.5))
                proxy.scrollTo("episodes", anchor: .top)
            }
            #endif
        }
    }

    private var tvDetailHero: some View {
        let text = detail.map(synopsisText)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                playbackBanner
                tmdbStatus
            }
            .frame(maxWidth: 1200, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) {
                HeroTitleArt(logo: tmdb.details?.logo, name: tmdb.details?.name ?? followingLine(currentVideo().name))
                FactsLine(values: ratingValues, size: 28) {
                    Text(heroFacts.isEmpty ? " " : heroFacts).font(.system(size: 28, weight: .medium)).opacity(0.7)
                }
                mediaBadgeRow().opacity(0.85)
                if let tagline = tmdb.details?.tagline, !tagline.isEmpty {
                    Text(tagline).font(.system(size: 26).italic()).lineLimit(1).opacity(0.6)
                }
            }
            HStack(alignment: .top, spacing: 72) {
                VStack(alignment: .leading, spacing: 22) {
                    bilibiliTVPlay
                    HStack(alignment: .top, spacing: 16) {
                        tvPlate("person.2", caption: L10n.text("Together"), id: "detail.watchTogether", focus: .together) {
                            if let episode = headlineEpisode?.episode { watchTogether(episode) }
                        }
                        .disabled(headlineEpisode == nil)
                        tvPlate("arrow.down.circle", caption: L10n.text("Cache"), id: "detail.download", focus: .download) {
                            choosingDownloads = true
                        }
                        .disabled(detail?.episodes.isEmpty ?? true)
                        // The heart needs no episodes (#5490): a title whose source gave no lines can still be
                        // saved, as Change Source beside it already could (#2434).
                        let saved = store.favorites.contains(videoFavorite())
                        tvPlate(saved ? "heart.fill" : "heart", tint: saved ? Brand.rose : nil, caption: L10n.text(saved ? "Saved" : "Favorite"),
                                id: "detail.favorite", focus: .favorite) {
                            store.favorites.toggle(videoFavorite())
                        }
                        // Held only while the details load: once they have failed, the title can still be
                        // saved from the list's own facts, as on a Bilibili page (#5490).
                        .disabled(detail == nil && error == nil)
                        // On even when the source gave no episodes: that is when another source is wanted (#2434).
                        tvPlate("magnifyingglass", caption: L10n.text("Change Source"), id: "detail.searchOtherSources", focus: .search) {
                            changeSource()
                        }
                    }
                }
                .frame(width: TVDetailMetrics.actionsWidth)
                .focusSection()
                if !text.isEmpty {
                    Button { showsTVSynopsis = true } label: {
                        Text(text).font(.system(size: 26)).lineSpacing(4).lineLimit(4).multilineTextAlignment(.leading)
                            .frame(maxWidth: 1000, alignment: .leading)
                    }
                    .buttonStyle(BilibiliTVPlateStyle())
                    .focused($tvHeroFocus, equals: .synopsis)
                    // The plate's padding outside the column, so the text lines up with Play's top.
                    .padding(.leading, -BilibiliTVPlateStyle.inset).padding(.top, -BilibiliTVPlateStyle.inset)
                    .accessibilityIdentifier("detail.synopsis")
                    .focusSection()
                }
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, TVDetailMetrics.gutter)
        .frame(maxWidth: .infinity, minHeight: 940, alignment: .bottomLeading)
    }

    /// One of the hero's square glass plates under Play, with its caption under it.
    private func tvPlate(_ symbol: String, tint: Color? = nil, caption: String, id: String, focus: TVHeroItem,
                         action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Button(action: action) { Image(systemName: symbol).foregroundStyle(tint ?? .primary).frame(maxWidth: .infinity) }
                .buttonStyle(DiscoverTVActionStyle(height: 76, font: 30, corner: 24))
                .focused($tvHeroFocus, equals: focus)
                .accessibilityLabel(caption).accessibilityIdentifier(id)
            Text(caption).font(.system(size: 22, weight: .medium)).lineLimit(1).opacity(0.6)
        }
        .frame(width: TVDetailMetrics.plateWidth)
    }

    /// The whole synopsis over the frosted picture: the hero shows four lines of it.
    private var tvSynopsisScreen: some View {
        ZStack(alignment: .bottomLeading) {
            TVCoverBackdrop(url: tmdb.details?.backdrop ?? video.poster, headers: tmdb.details?.backdrop == nil ? video.posterHeaders : [:],
                            frosted: true)
            VStack(alignment: .leading, spacing: 24) {
                Text(tmdb.details?.name ?? followingLine(currentVideo().name)).font(.system(size: 52, weight: .bold)).lineLimit(2)
                if !heroFacts.isEmpty || !ratingValues.isEmpty {
                    FactsLine(values: ratingValues, size: 26) { Text(heroFacts).font(.system(size: 26)).opacity(0.6) }
                }
                Text(detail.map(synopsisText) ?? "").font(.system(size: 30)).lineSpacing(6).lineLimit(16)
            }
            .frame(maxWidth: 1300, alignment: .leading)
            .padding(TVDetailMetrics.gutter)
            // Something must hold focus for Menu to close the page.
            .focusable()
        }
        .ignoresSafeArea().foregroundStyle(.white).preferredColorScheme(.dark)
    }

    /// Play, or Continue the part watched last, as wide as the actions under it.
    @ViewBuilder private var bilibiliTVPlay: some View {
        let continuation = detail.flatMap { watchHistory?.continuation(in: $0.episodes) }
        if let detail, let first = continuation ?? activeEpisodes.first ?? detail.episodes.first {
            Button { startRequest { await play(first) } } label: {
                HStack(spacing: 12) {
                    if loadingEpisode == first.id { ProgressView() } else { Image(systemName: "play.fill") }
                    Text(L10n.text(first.id == continuation?.id ? "Continue" : "Play"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(DiscoverTVActionStyle(height: 82, font: 30))
            .focused($playFocused)
            .accessibilityIdentifier("detail.play")
        } else if detail == nil, error == nil {
            // Holds focus while the details load, so Back leaves the page.
            SkeletonBlock(cornerRadius: 41).frame(height: 82).loadingFocus(takeFocus: true) { dismiss() }
        } else {
            playControl
        }
    }
}
#endif

extension SiteContentView {
    /// An UP主's space (`up_<mid>` and its other listings).
    var isBilibiliSpace: Bool { site.isBilibili && folder.flatMap { BilibiliAPI.creator(category: $0.id) } != nil }

    /// Bilibili's videos as its own apps show them on iPhone, iPad and the Mac: 16:9 covers, two or more across, rather
    /// than cropped into posters. Anime and films (whose covers are posters) keep the posters. So does any source whose
    /// TVBox `style` says its covers are wider than tall (#3220).
    var showsBilibiliTiles: Bool {
        #if os(tvOS)
        false
        #else
        site.landscapeCovers || site.isBilibili && browser.videos.first.map { BilibiliAPI.isVideo($0.id) } == true
        #endif
    }

    /// What the loading tiles stand in for, before the list says.
    var expectsBilibiliTiles: Bool {
        #if os(tvOS)
        false
        #else
        site.landscapeCovers || site.isBilibili && !BilibiliAPI.listsPosters(category: browser.category)
        #endif
    }

    /// An UP主's space on Apple TV: its own page (`BilibiliTVSpacePage`), without the source's search field and banner.
    var showsBilibiliTVSpace: Bool {
        #if os(tvOS)
        site.isBilibili && folder.flatMap { BilibiliAPI.creator(category: $0.id) } != nil
        #else
        false
        #endif
    }
}

#if os(tvOS)
extension SiteContentView {
    @ViewBuilder var bilibiliTVSpace: some View {
        if let folder, let mid = BilibiliAPI.creator(category: folder.id) {
            BilibiliTVSpacePage(mid: mid, name: folder.name, tabs: BilibiliSpaceHeader.tabs(mid),
                                category: browser.category.isEmpty ? folder.id : browser.category, latest: browser.videos.first,
                                open: { id in startRequest { await browser.load(.list(category: id, query: "", page: 1), client: client) } }) {
                spaceGrid
            }
        }
    }

    /// The space's listing as Bilibili's 16:9 tiles, four across, with the page's loading, error and Load More states.
    @ViewBuilder private var spaceGrid: some View {
        if let error = browser.error {
            let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
            ErrorState(
                title: L10n.text("Unable to load this source"),
                message: shown.message,
                details: shown.details,
                retry: { startRequest { await browser.load(browser.request, client: client) } },
                goBack: { dismiss() },
                busy: browser.busy
            )
        } else if browser.videos.isEmpty && browser.loaded && !browser.busy {
            EmptyResults(symbol: "film", title: L10n.text("No Videos"))
        }
        LazyVGrid(columns: BilibiliTVSpacePage<EmptyView>.columns, alignment: .leading, spacing: 56) {
            if browser.videos.isEmpty && browser.error == nil && (browser.busy || !browser.loaded) {
                ForEach(0..<8, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08)).aspectRatio(16.0 / 9.0, contentMode: .fit)
                }
            }
            ForEach(browser.videos) { video in
                RouteLink { CatalogDestination(video: video, client: client) } label: { BilibiliVideoTile(video: video) }
                    .cardButton()
                    .onAppear {
                        guard browser.moreError == nil, video.id == browser.videos.last?.id else { return }
                        Task { await loadMore() }
                    }
            }
        }
        .opacity(browser.busy && !browser.videos.isEmpty ? 0.55 : 1).animation(.smooth, value: browser.busy)
        if !browser.videos.isEmpty && (browser.hasMore || browser.loadingMore || browser.moreError != nil) {
            loadMoreFooter.tvFocusSection()
        }
    }
}
#else
extension SiteContentView {
    var bilibiliTVSpace: some View { EmptyView() }
}
#endif

#if os(tvOS) || os(macOS)
/// The title as TMDB's logo when it has one (the name until the logo is in, and instead of one that fails), else the
/// name. Apple TV's size by default; the Mac's hero passes its own.
struct HeroTitleArt: View {
    let logo: URL?
    let name: String
    var fontSize: CGFloat = 64
    var logoHeight: CGFloat = 170
    var logoMaxWidth: CGFloat = 720
    var textMaxWidth: CGFloat = 1300
    @State private var aspect: CGFloat?
    private var nameText: some View {
        Text(name).font(.system(size: fontSize, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
            .frame(maxWidth: textMaxWidth, alignment: .leading)
            .shadow(color: .black.opacity(0.45), radius: fontSize / 5)
    }
    var body: some View {
        if let logo {
            // Wide logos get a width limit, tall ones a height limit.
            let ratio = max(aspect ?? 3, 0.5)
            let width = min(logoMaxWidth, logoHeight * ratio)
            TMDBArtwork(url: logo, maxPixels: 1000, fill: false, aspect: $aspect)
                .frame(width: aspect == nil ? nil : width, height: aspect == nil ? nil : width / ratio, alignment: .leading)
                .shadow(color: .black.opacity(0.35), radius: 16)
                .overlay(alignment: .leading) { if aspect == nil { nameText } }
                .accessibilityLabel(name)
        } else {
            nameText
        }
    }
}
#endif

#if os(tvOS)
/// The cover behind Apple TV's loading page, as the Bilibili page's: a landscape cover across the screen, sharp; a
/// poster, which would crop to a few enlarged pixels, as a soft blur of its colours. Darker toward the text.
enum TVHeroItem: Hashable { case together, download, favorite, search, synopsis }

private enum TVDetailMetrics {
    static let gutter: CGFloat = 96
    /// Play, and the plates under it.
    static let actionsWidth: CGFloat = 540
    static let plateWidth: CGFloat = 123
}

private struct TVCoverBackdrop: View {
    let url: URL?
    let headers: [String: String]
    /// Past the hero: frosted, so the rows read over it.
    var frosted = false
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Color.black
            if let image {
                let landscape = CGFloat(image.width) / CGFloat(max(1, image.height)) >= 1.3
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).clipped()
                    .blur(radius: landscape ? 0 : 60, opaque: true)
                    .saturation(landscape ? 1 : 1.25)
                    .transition(.opacity)
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.55), location: 0.5),
                                   .init(color: .clear, location: 0.85)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.2), .init(color: .black.opacity(0.92), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            Rectangle().fill(.regularMaterial).opacity(frosted ? 1 : 0)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.35), value: frosted)
        .animation(.easeInOut(duration: 0.4), value: image != nil)
        .task(id: url) {
            guard let url else { return }
            let loaded = await TMDBArtwork.load(url, maxPixels: 1600, headers: headers)
            // Over black first: the opaque blur leaves a transparent cover's outline as holes in the page.
            image = await Task.detached(priority: .utility) { loaded.map(OpaqueArtwork.onBlack) }.value
        }
    }
}
#endif

extension VideoDetailView {
    /// TMDB's facts (2026 · Drama · ★ 7.0), else the source's note, year and name: the line under the hero's title.
    private var heroFacts: String {
        if tmdb.details != nil, !ratingFacts.isEmpty { return ratingFacts }
        let current = currentVideo()
        return [current.remarks, current.year ?? "", client.site.name, ratingFacts].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

#if os(macOS)
// MARK: The Mac's video page

/// The Mac's video page in Apple TV's language: the backdrop across the window, under the toolbar and the sidebar; over
/// its foot the title once, one line of facts, Play with the actions as glass plates under it, and the synopsis (for
/// Bilibili, the UP主 and the description) beside them; then the episodes and the rest on the page. The toolbar takes
/// the title once the hero has scrolled away.
extension VideoDetailView {
    var macPage: some View {
        Group {
            if client.site.isBilibili && BilibiliAPI.isVideo(video.id) { bilibiliMacPage } else { macDetailPage }
        }
        .navigationTitle(macPastHero ? followingLine(detail?.name ?? video.name) : "")
        // Always dark, as the comic and novel pages (#7755): the hero darkens its leading edge to 80% black under the
        // back chevron whatever the cover, so a bright cover's light toolbar drew a black chevron on black on macOS 15,
        // whose toolbar buttons have no platter.
        .artUnderToolbar(titled: macPastHero)
        .macCircularBackButton()
    }

    private var bilibiliMacPage: some View {
        let current = currentVideo()
        return BilibiliMacVideoPage(
            bvid: video.id, title: detail?.name ?? video.name, cover: current.poster, coverHeaders: current.posterHeaders,
            synopsis: detail.map(synopsisText) ?? "", creator: bilibiliCreator, client: client,
            saved: store.favorites.contains(videoFavorite()), toggleSaved: { store.favorites.toggle(videoFavorite()) },
            download: { choosingDownloads = true }, together: bilibiliTogether, hasParts: activeEpisodes.count > 1, pastHero: $macPastHero
        ) {
            macPlay
        } parts: {
            episodePanel
        } status: {
            playbackBanner
            if detail == nil, let error { errorCard(error) }
        }
    }

    private var macDetailPage: some View {
        GeometryReader { geometry in
            let height = MacHeroMetrics.height(for: geometry.size)
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    macHero(height: height, width: geometry.size.width)
                    VStack(alignment: .leading, spacing: 26) {
                        playbackBanner
                        tmdbStatus
                        if detail != nil {
                            sourceExtras
                            episodePanel
                            sourceRelated
                            tmdbExtras
                        } else if let error {
                            errorCard(error)
                        }
                    }
                    .padding(.horizontal, MacHeroMetrics.gutter)
                }
                .padding(.bottom, 40)
            }
            // From the window's top edge: the picture runs on under the toolbar, as Discover's title page.
            .ignoresSafeArea(edges: .top)
            .macHeroScroll(heroHeight: height, past: $macPastHero)
        }
        .animation(.smooth(duration: 0.45), value: tmdb.details)
        .animation(.smooth(duration: 0.3), value: tmdb.phase)
    }

    private func macHero(height: CGFloat, width: CGFloat) -> some View {
        let text = detail.map(synopsisText)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let backdrop = tmdb.details?.backdrop
        return MacVideoHero(height: height, width: width, backdrop: backdrop ?? video.poster,
                            backdropHeaders: backdrop == nil ? video.posterHeaders : [:]) {
            VStack(alignment: .leading, spacing: 8) {
                HeroTitleArt(logo: tmdb.details?.logo, name: tmdb.details?.name ?? shownTitle(currentVideo().name),
                             fontSize: 40, logoHeight: 96, logoMaxWidth: 420, textMaxWidth: 760)
                // A line kept while the facts load, so the hero doesn't move when they come in.
                FactsLine(values: ratingValues, size: 15) {
                    Text(heroFacts.isEmpty ? " " : heroFacts).font(.system(size: 14, weight: .medium)).opacity(0.75)
                }
                mediaBadgeRow().opacity(0.85)
                if let tagline = tmdb.details?.tagline, !tagline.isEmpty {
                    Text(tagline).font(.system(size: 14).italic()).lineLimit(1).opacity(0.6)
                }
            }
        } actions: {
            VStack(alignment: .leading, spacing: 18) {
                macPlay
                HStack(alignment: .top, spacing: 6) {
                    MacPlate(symbol: "person.2", caption: L10n.text("Together"), id: "detail.watchTogether") {
                        if let episode = headlineEpisode?.episode { watchTogether(episode) }
                    }
                    .disabled(headlineEpisode == nil).help(L10n.text("Watch Together"))
                    MacPlate(symbol: "arrow.down.circle", caption: L10n.text("Cache"), id: "detail.download") { choosingDownloads = true }
                        .disabled(detail?.episodes.isEmpty ?? true)
                    // The heart needs no episodes (#5490): a title whose source gave no lines can still be
                    // saved, as Change Source beside it already could (#2434).
                    let saved = store.favorites.contains(videoFavorite())
                    MacPlate(symbol: "heart", caption: L10n.text(saved ? "Saved" : "Favorite"), on: saved, id: "detail.favorite") {
                        store.favorites.toggle(videoFavorite())
                    }
                    // Held only while the details load: once they have failed, the title can still be
                    // saved from the list's own facts, as on a Bilibili page (#5490).
                    .disabled(detail == nil && error == nil)
                    // On even when the source gave no episodes: that is when another source is wanted (#2434).
                    MacPlate(symbol: "magnifyingglass", caption: L10n.text("Change Source"), id: "detail.searchOtherSources") { changeSource() }
                }
            }
        } side: {
            if !text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    MacHeroSynopsis(text: text)
                    // Translate under the synopsis (#6673), when it is in another language.
                    if let detail { DetailTranslateButton(translation: translation, texts: translatableTexts(detail)) }
                }
            }
        }
    }

    /// Play, or Continue the episode watched last, as wide as the plates under it; Retry when the details failed.
    @ViewBuilder private var macPlay: some View {
        let continuation = detail.flatMap { watchHistory?.continuation(in: $0.episodes) }
        if let detail, let first = continuation ?? activeEpisodes.first ?? detail.episodes.first {
            Button { startRequest { await play(first) } } label: {
                HStack(spacing: 8) {
                    if loadingEpisode == first.id { PlateSpinner() } else { Image(systemName: "play.fill") }
                    Text(L10n.text(first.id == continuation?.id ? "Continue" : "Play"))
                }
                .font(.headline).lineLimit(1).frame(maxWidth: .infinity)
            }
            .controlButton(prominent: true).tint(Brand.accent).appControlSize(.large)
            .accessibilityIdentifier("detail.play")
        } else if detail == nil, error == nil {
            SkeletonBlock(cornerRadius: 20).frame(height: 40)
        } else if detail == nil {
            Button { startRequest { await loadDetail() } } label: {
                Label(L10n.text("Retry"), systemImage: "arrow.clockwise").font(.headline).frame(maxWidth: .infinity)
            }
            .controlButton(prominent: true).tint(Brand.accent).appControlSize(.large)
            .disabled(busy)
            .accessibilityIdentifier("detail.retry")
        }
    }
}

enum MacHeroMetrics {
    static let gutter: CGFloat = 40
    /// Play, and the plates under it: room for five.
    static let actionsWidth: CGFloat = 344
    /// Below this width the synopsis goes under the actions.
    static let compactWidth: CGFloat = 820
    /// Most of the window, as Apple TV's hero fills the screen, with the first row peeking in under it.
    static func height(for size: CGSize) -> CGFloat { max(420, min(size.height * 0.8, size.width * 0.6, 760)) }
}

/// The hero of the Mac's video pages: the backdrop behind it all, and at its foot the heading, then the actions with the
/// side column (the synopsis, the UP主) beside them, or under them in a narrow window.
struct MacVideoHero<Heading: View, Actions: View, Side: View>: View {
    let height: CGFloat
    let width: CGFloat
    let backdrop: URL?
    var backdropHeaders: [String: String] = [:]
    /// A picture already loaded (a comic's cover, which its source fetches), in place of `backdrop`.
    var backdropImage: CGImage? = nil
    /// A portrait cover shown large in the top trailing corner over the blur (a comic's), as Apple TV's Bilibili page.
    var art: CGImage? = nil
    @ViewBuilder let heading: Heading
    @ViewBuilder let actions: Actions
    @ViewBuilder let side: Side

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            heading
            if width < MacHeroMetrics.compactWidth {
                VStack(alignment: .leading, spacing: 22) {
                    actions.frame(width: MacHeroMetrics.actionsWidth, alignment: .leading)
                    side.frame(maxWidth: 560, alignment: .leading)
                }
            } else {
                HStack(alignment: .top, spacing: 48) {
                    actions.frame(width: MacHeroMetrics.actionsWidth, alignment: .leading)
                    side.frame(maxWidth: 560, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, MacHeroMetrics.gutter).padding(.bottom, 44)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
        .background { MacHeroBackdrop(url: backdrop, headers: backdropHeaders, picture: backdropImage, art: art).discoverFullBleed() }
        .foregroundStyle(.white)
    }
}

/// The picture behind the Mac's hero, as Apple TV's: a landscape cover sharp across it; a poster, which would crop to a
/// few enlarged pixels, as a soft blur of its colours. Darker toward the text, and its foot fades into the page.
struct MacHeroBackdrop: View {
    let url: URL?
    let headers: [String: String]
    var picture: CGImage? = nil
    var art: CGImage? = nil
    @State private var image: CGImage?

    /// The picture shown sharp in the corner: the art handed in, else a portrait poster, which the blur alone would hide
    /// (a title without TMDB's backdrop has only the source's poster).
    private var shownArt: CGImage? {
        if let art { return art }
        guard let poster = picture ?? image, CGFloat(poster.width) / CGFloat(max(1, poster.height)) < 1.3 else { return nil }
        return poster
    }
    var body: some View {
        ZStack {
            Color.black
            if let image = picture ?? image {
                let landscape = CGFloat(image.width) / CGFloat(max(1, image.height)) >= 1.3
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).clipped()
                    .blur(radius: landscape ? 0 : 50, opaque: true)
                    .saturation(landscape ? 1 : 1.25)
                    .transition(.opacity)
            }
            if let art = shownArt {
                // Sharp, at about its own size from the top trailing corner, its leading edge and foot fading into the blur.
                GeometryReader { proxy in
                    Image(decorative: art, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: proxy.size.width * 0.55, maxHeight: proxy.size.height * 0.86)
                        .mask {
                            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                        .mask {
                            LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
                .transition(.opacity)
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.8), location: 0), .init(color: .black.opacity(0.45), location: 0.45),
                                   .init(color: .clear, location: 0.8)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.93), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.4), value: (picture ?? image) != nil)
        // A new picture (TMDB's backdrop after the cover) replaces the old one once it is in.
        .task(id: url) { if let url, let loaded = await TMDBArtwork.load(url, maxPixels: 2000, headers: headers) { image = loaded } }
    }
}

/// One of the hero's round glass plates with its word or count under it.
struct MacPlate: View {
    let symbol: String
    let caption: String
    var on = false
    var tint: Color = Brand.rose
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { WatchPlateLabel(symbol: symbol, caption: caption, on: on, tint: tint) }
            .buttonStyle(.plain)
            .accessibilityLabel(caption).accessibilityIdentifier(id).help(caption)
    }
}

/// A plate that opens a menu (Bilibili's coins, More).
struct MacPlateMenu<Content: View>: View {
    let symbol: String
    let caption: String
    var on = false
    var tint: Color = Brand.rose
    let title: String
    let id: String
    @ViewBuilder let content: Content
    var body: some View {
        Menu { content } label: { WatchPlateLabel(symbol: symbol, caption: caption, on: on, tint: tint) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(title).accessibilityIdentifier(id).help(title)
    }
}

/// A few lines of the synopsis beside the actions; a click shows all of it.
struct MacHeroSynopsis: View {
    let text: String
    var lines = 4
    @State private var shown = false
    var body: some View {
        Button { shown = true } label: {
            Text(text).font(.system(size: 14)).lineSpacing(3).lineLimit(lines).multilineTextAlignment(.leading)
                .opacity(0.85).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("detail.synopsis")
        .popover(isPresented: $shown, arrowEdge: .top) {
            let full = Text(text).font(.body).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(20)
            if text.count > 500 {
                ScrollView { full }.frame(width: 460, height: 440)
            } else {
                full.frame(width: 460)
            }
        }
    }
}

extension View {
    /// Tells the page when its hero has scrolled away, so the toolbar can take the title.
    func macHeroScroll(heroHeight: CGFloat, past: Binding<Bool>) -> some View {
        onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > heroHeight - 140 } action: { _, value in
            past.wrappedValue = value
        }
    }
}
#endif

// MARK: Other seasons (#1066)

/// A series' other seasons on the same source, beside its episodes (#1066). Sources list each season as a title of its
/// own, so the next one meant another search. Nothing is asked of the source until this is tapped; then one search of
/// the title without its season lists the seasons it finds, and picking one opens its page.
struct SeasonsButton: View {
    let video: Video
    let client: CatalogClient
    /// The title as the page shows it, for the season on the button: the line chosen can be another season than `video`'s.
    let shownName: String
    /// In the episode header, match the glass capsule used by All.
    var capsule = false
    /// The app's light or dark look when the page forces its own (Discover detail): the sheet's rows otherwise
    /// inherit the page's white text while the sheet background follows the app, going white on white (#2536).
    var appColorScheme: ColorScheme? = nil
    /// Plays an episode picked from the merged seasons list, as the page's own episodes play, under the season
    /// title it belongs to. Nil leaves the merged entry out of the sheet.
    var play: ((Video, Episode) -> Void)? = nil
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var showsSeasons = false

    /// Offered for a series (more than one episode) on a source that searches. Not Bilibili, whose seasons are its own
    /// pages, nor a drive, whose folders list them.
    static func offered(for video: Video, episodes: Int, site: Site) -> Bool {
        episodes > 1 && site.searchable && !site.isBilibili && !site.isCloudFiles && !SeasonTitles.query(for: video.name).isEmpty
    }

    var body: some View {
        Button { showsSeasons = true } label: {
            #if os(tvOS)
            HStack(spacing: 10) { Image(systemName: "square.stack"); Text(title) }
            #else
            if capsule {
                EpisodeDropdownLabel(title: title).fixedSize()
            } else {
                HStack(spacing: 3) { Text(title); Image(systemName: "chevron.down").font(.caption.weight(.semibold)) }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize().frame(minHeight: 32).contentShape(Rectangle())
            }
            #endif
        }
        #if os(tvOS)
        .glassPill()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(L10n.text("Other Seasons"))
        .accessibilityIdentifier("episodes.seasons")
        #if DEBUG
        // `-qaSeasons 1` opens the seasons a moment after the page.
        .task { if UserDefaults.standard.bool(forKey: "qaSeasons") { try? await Task.sleep(for: .seconds(2)); showsSeasons = true } }
        #endif
        #if os(tvOS)
        // Full screen, as the TV presents things: the small sheet's focused row turned white under the page's
        // white text, so the season's name vanished (owner, 12-22).
        .fullScreenCover(isPresented: $showsSeasons) { seasons }
        #else
        .sheet(isPresented: $showsSeasons) { seasons }
        #endif
    }

    private var seasons: some View {
        // Pushed on the page's own stack; with none to push on, inside the sheet.
        SeasonsSheet(video: video, client: client, appColorScheme: appColorScheme, play: play, open: openRoute.map { openRoute in
            { found in
                showsSeasons = false
                openRoute(Route { AnyView(CatalogDestination(video: found.video, client: client)) })
            }
        })
        // Passed on by hand: an iPad app on a Mac lost the store in sheets (#1163).
        .environment(store)
    }

    /// The season this title names (第 16 季), or 选季 when it names none.
    private var title: String {
        SeasonTitles.parse(shownName).season.map { L10n.text("Season %@", String($0)) } ?? L10n.text("Other Seasons")
    }
}

/// The seasons found on the source, this one checked. One search when it opens, one more for the next season by its
/// own name when the first didn't bring it, and one for each season below this one the answers skipped: some sources
/// answer with only a few titles (#1627).
struct SeasonsSheet: View {
    let video: Video
    let client: CatalogClient
    /// The app's look: a Discover page paints itself in its artwork's colours, so the sheet's inherited text would
    /// otherwise be white against the app-coloured background (#2536). Mirrors All Episodes' `AppColorScheme`.
    let appColorScheme: ColorScheme?
    let play: ((Video, Episode) -> Void)?
    let open: ((SeasonTitles.Found) -> Void)?
    var inPlayer = false
    @Environment(\.dismiss) private var dismiss
    @State private var found: [SeasonTitles.Found]?
    @State private var failed: String?
    @State private var attempt = 0

    var body: some View {
        #if os(tvOS)
        NavigationStack { tvPage }
            .task(id: attempt) { await search() }
        #else
        NavigationStack {
            Group {
                if let found { list(found) }
                else if let failed {
                    VStack(spacing: 14) {
                        Text(failed).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(L10n.text("Try Again")) { self.failed = nil; attempt += 1 }
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(L10n.text("Searching…")).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(L10n.text("Other Seasons"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        #if !os(tvOS)
        // The Discover page forces its artwork's colour scheme onto everything it presents; the sheet's rows must
        // use the app's own look instead (All Episodes does the same), or the text is white on white in daylight (#2536).
        .modifier(AppColorScheme(scheme: appColorScheme))
        #endif
        #if os(iOS)
        .environment(\.glassControls, true)
        .presentationDetents([.medium, .large])
        #elseif os(macOS)
        .frame(minWidth: 380, minHeight: 360)
        #endif
        .task(id: attempt) { await search() }
        #endif
    }

    #if os(tvOS)
    /// Apple TV: the title and Done on the left, the seasons as glass rows on the right, as Settings' pages are drawn.
    private var tvPage: some View {
        TVSettingsLayout {
            VStack(spacing: 30) {
                TVSettingsSymbol(name: "square.stack")
                VStack(spacing: 10) {
                    Text(L10n.text("Other Seasons")).font(.system(size: 44, weight: .bold))
                    Text(SeasonTitles.parse(video.name).core.isEmpty ? video.name : SeasonTitles.parse(video.name).core)
                        .font(.system(size: 24)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2)
                }
                .accessibilityElement(children: .combine)
                Button { dismiss() } label: { Label(L10n.text("Done"), systemImage: "checkmark").frame(width: 300) }
                    .glassPill()
            }
            .tvFocusSection()
        } list: {
            if let found {
                if found.count >= 2, let play {
                    TVSettingsSection {
                        NavigationLink {
                            MergedSeasonsView(seasons: found, client: client, play: play, close: { dismiss() })
                        } label: {
                            TVSettingsRowLabel(title: L10n.text("All Seasons' Episodes"), chevron: true)
                        }
                        .glassRow()
                    }
                }
                TVSettingsSection(footer: found.count < 2 ? L10n.text("No other seasons found on this source.") : nil) {
                    ForEach(found) { item in tvRow(item) }
                }
            } else if let failed {
                TVSettingsSection(footer: failed) {
                    TVSettingsAction(title: L10n.text("Try Again")) { self.failed = nil; attempt += 1 }
                }
            } else {
                HStack(spacing: 20) {
                    ProgressView()
                    Text(L10n.text("Searching…")).font(.system(size: 28)).foregroundStyle(.secondary)
                }
                .padding(.leading, 28)
            }
        }
        .background { Color.black.ignoresSafeArea() }
        .foregroundStyle(Color.primary)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func tvRow(_ item: SeasonTitles.Found) -> some View {
        let current = item.video.id == video.id
        let label = TVSettingsRowLabel(title: L10n.text("Season %@", String(item.season)),
                                       detail: item.video.remarks.isEmpty ? item.video.name : "\(item.video.name) · \(item.video.remarks)",
                                       value: current ? "✓" : nil, chevron: !current)
        Group {
            if current || open != nil {
                Button { if current { dismiss() } else { open?(item) } } label: { label }
            } else if inPlayer, let play {
                NavigationLink { MergedSeasonsView(seasons: [item], client: client, play: play, close: { dismiss() }) } label: { label }
            } else {
                NavigationLink { CatalogDestination(video: item.video, client: client) } label: { label }
            }
        }
        .glassRow()
        .accessibilityAddTraits(current ? .isSelected : [])
    }
    #endif

    private func list(_ found: [SeasonTitles.Found]) -> some View {
        List {
            // Every season's episodes on one page, grouped by season, for a series whose seasons are separate
            // titles on the source: picking a season above still opens its own page.
            if found.count >= 2, let play {
                Section {
                    NavigationLink {
                        MergedSeasonsView(seasons: found, client: client, play: play, close: { dismiss() })
                    } label: {
                        Label(L10n.text("All Seasons' Episodes"), systemImage: "square.stack")
                    }
                }
            }
            Section {
                ForEach(found) { item in
                    let current = item.video.id == video.id
                    Group {
                        if current || open != nil {
                            Button { if current { dismiss() } else { open?(item) } } label: { row(item, current: current) }
                        } else if inPlayer, let play {
                            NavigationLink { MergedSeasonsView(seasons: [item], client: client, play: play, close: { dismiss() }) } label: { row(item, current: false) }
                        } else {
                            NavigationLink { CatalogDestination(video: item.video, client: client) } label: { row(item, current: false) }
                        }
                    }
                    #if !os(tvOS)
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityAddTraits(current ? .isSelected : [])
                }
            } footer: {
                if found.count < 2 { Text(L10n.text("No other seasons found on this source.")) }
            }
        }
    }

    private func row(_ item: SeasonTitles.Found, current: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.text("Season %@", String(item.season))).font(.headline)
                Text(item.video.remarks.isEmpty ? item.video.name : "\(item.video.name) · \(item.video.remarks)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if current { Image(systemName: "checkmark").foregroundStyle(Brand.accent) }
        }
        .contentShape(Rectangle())
    }

    private func search() async {
        do {
            let client = client
            let seasons = try await SeasonTitles.discover(for: video) { query in
                try await client.list(category: nil, query: query, page: 1).videos
            }
            guard !Task.isCancelled else { return }
            Diagnostics.shared.record(.info, "seasons", "source=\(client.site.key) found=\(seasons.map(\.season))")
            found = seasons
            #if DEBUG
            // `-qaSeasonsOpen <n>` then opens season n, as a tap on its row.
            let wanted = UserDefaults.standard.integer(forKey: "qaSeasonsOpen")
            if wanted > 0, let item = seasons.first(where: { $0.season == wanted }) {
                try? await Task.sleep(for: .seconds(3))
                if let open { open(item) }
            }
            #endif
        } catch {
            guard !Task.isCancelled else { return }
            failed = error.localizedDescription
        }
    }
}

/// Every season's episodes on one page, grouped by season. The seasons are separate titles on the source, so each
/// one's details are asked for here, only when this page opens, three at a time as the seasons search asks for the
/// seasons it skipped (#1627). One line per season — the first that can play, as a season's own page opens — and a
/// season whose details fail, or come back with no episodes, is left out and named below the list. Picking an
/// episode closes the sheet and plays it as the page behind would, under its own season's title.
private struct MergedSeasonsView: View {
    @Environment(Store.self) private var store
    let seasons: [SeasonTitles.Found]
    let client: CatalogClient
    let play: (Video, Episode) -> Void
    /// Closes the seasons sheet itself, not just this page of it, so the player behind it shows.
    let close: () -> Void
    @State private var groups: [SeasonGroup]?
    @State private var missing: [Int] = []

    private struct SeasonGroup: Identifiable {
        let season: Int
        let video: Video
        let episodes: [Episode]
        var id: Int { season }
    }

    var body: some View {
        Group {
            if let groups, !groups.isEmpty {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(Array(group.episodes.enumerated()), id: \.offset) { _, episode in
                                Button {
                                    close()
                                    play(group.video, episode)
                                } label: {
                                    Text(ContentText.display(episode.name)).lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                #if !os(tvOS)
                                .buttonStyle(.plain)
                                #endif
                            }
                        } header: {
                            Text(L10n.text("Season %@", String(group.season)))
                        }
                    }
                    if !missing.isEmpty {
                        Section {
                        } footer: {
                            Text(L10n.text("Some seasons could not be loaded and are left out: %@.",
                                           missing.map { String($0) }.joined(separator: ", ")))
                        }
                    }
                }
            } else if groups != nil {
                Text(L10n.text("Some seasons could not be loaded and are left out: %@.",
                               missing.map { String($0) }.joined(separator: ", ")))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.text("Loading…")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(L10n.text("All Seasons' Episodes"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
    }

    private func load() async {
        guard groups == nil else { return }
        let client = client
        let loaded = await withTaskGroup(of: (Int, Video?).self) { group in
            var pending = seasons.makeIterator()
            var answers: [Int: Video] = [:]
            for _ in 0..<3 {
                if let item = pending.next() {
                    group.addTask { (item.season, try? await client.detail(item.video.id)) }
                }
            }
            while let (season, detail) = await group.next() {
                if let detail { answers[season] = detail }
                if let item = pending.next() {
                    group.addTask { (item.season, try? await client.detail(item.video.id)) }
                }
            }
            return answers
        }
        guard !Task.isCancelled else { return }
        var groups: [SeasonGroup] = []
        var missing: [Int] = []
        for item in seasons {
            guard let detail = loaded[item.season], !detail.episodes.isEmpty else {
                missing.append(item.season)
                continue
            }
            var flags: [String] = []
            for episode in detail.episodes where !flags.contains(episode.flag) { flags.append(episode.flag) }
            // Every season is a new title; its picker is a manual choice, so the preferred visible line can
            // be offered here too. Without a matching preference, leave the existing policy untouched.
            let rule = store.sourceLines.resolved(for: client, order: PreferredCloudLine.currentOrder(), hideFast: PlaybackLineFilter.isHideFast())
            let orderedFlags = PreferredCloudLine.ordered(flags, by: rule.order)
            let flag = PreferredCloudLine.match(flags, hideFast: rule.hideFast, order: rule.order)?.flag
                ?? CloudDrive.preferredFlag(orderedFlags) ?? orderedFlags.first ?? ""
            // The details may answer under another id than the season was found by; history keeps the found one,
            // as a season's own page keeps the id it was opened with.
            groups.append(SeasonGroup(season: item.season, video: detail.opened(as: item.video.id),
                                episodes: detail.episodes.filter { $0.flag == flag }))
        }
        self.missing = missing
        self.groups = groups
    }
}

extension View {
    /// Tells the page whether it has scrolled further down than `offset` (the back-to-top button, #3156). Scroll
    /// geometry needs iOS 18 and tvOS 18; on iOS 17 the flag stays false, and the page has no button.
    @ViewBuilder func scrolledDown(past offset: CGFloat, into flag: Binding<Bool>) -> some View {
        if #available(iOS 18, tvOS 18, macOS 15, *) {
            onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > offset } action: { _, value in
                flag.wrappedValue = value
            }
        } else {
            self
        }
    }
}

/// The spinner standing in for Play's icon while the episode's address loads. A spinner takes the button's tint, which
/// on a prominent button is the accent its plate is filled with: it was invisible, an empty space that pushed
/// "Continue" off centre (#3497). It takes the label's colour instead; Apple TV's glass buttons have no accent plate.
private struct PlateSpinner: View {
    var body: some View {
        #if os(tvOS)
        ProgressView().appControlSize(.small)
        #else
        ProgressView().appControlSize(.small).tint(Brand.onAccent)
        #endif
    }
}

#if !os(tvOS)
extension View {
    /// Pull to refresh on a page that offers it; any other page keeps the plain scroll, with no spinner that does nothing.
    /// `enabled` must not change while the view lives: the scroll view would be made anew.
    @ViewBuilder func refreshable(if enabled: Bool, action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        if enabled { refreshable { await action() } } else { self }
    }
}
#endif

#if !os(tvOS)
/// A place on a scrolling page to come back to, for content that folds away above the finger. The pages that show a
/// `VideoDetailView` scroll in views of their own, so it finds the one it is in.
@MainActor private final class PagePlace {
    /// Room left above it, clear of the fade at a page's top.
    private static let margin = 28.0
    #if os(macOS)
    fileprivate weak var view: NSView?
    func reveal() {
        guard let view, let scroll = view.enclosingScrollView, let page = scroll.documentView else { return }
        let clip = scroll.contentView, y = view.convert(view.bounds, to: page).minY - Self.margin
        guard page.isFlipped, y < clip.bounds.minY else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: max(0, y)))
        } completionHandler: { MainActor.assumeIsolated { scroll.reflectScrolledClipView(clip) } }
    }
    struct Finder: NSViewRepresentable {
        let place: PagePlace
        func makeNSView(context: Context) -> NSView { let view = NSView(); place.view = view; return view }
        func updateNSView(_ view: NSView, context: Context) { place.view = view }
    }
    #else
    fileprivate weak var view: UIView?
    func reveal() {
        guard let view, let scroll = sequence(first: view, next: \.superview).lazy.compactMap({ $0 as? UIScrollView }).first else { return }
        let top = scroll.adjustedContentInset.top, y = view.convert(view.bounds, to: scroll).minY - Self.margin
        guard y < scroll.contentOffset.y + top else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: max(-top, y - top)), animated: true)
    }
    struct Finder: UIViewRepresentable {
        let place: PagePlace
        func makeUIView(context: Context) -> UIView { let view = UIView(); view.isUserInteractionEnabled = false; place.view = view; return view }
        func updateUIView(_ view: UIView, context: Context) { place.view = view }
    }
    #endif
}
#endif
