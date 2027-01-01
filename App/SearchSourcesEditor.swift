import SwiftUI
import TVCore

/// Which sources Global Search asks (#1552), without hiding them from browsing: a tick is a source searched. The rule
/// on top decides what a source the subscription adds later does: searched too (leave out the unticked ones), or not
/// until it is ticked (search only the ticked ones). Each change is saved at once.
struct SearchSourcesEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Groups opened, by group id. Every group starts folded (#3870): a subscription can list dozens of sources in each,
    /// and open lists buried the groups below the first; each header still shows how many of its sources are ticked.
    /// A lone group starts open, as there is nothing below it to reach.
    @State private var expanded = Set<String>()
    @State private var query = ""
    /// Naming a new saved group, or renaming one (#3404, #6983).
    @State private var namingGroup = false
    @State private var groupName = ""
    @State private var renamingGroup: SearchSources.SavedGroup?
    #if os(tvOS)
    /// A Simultaneous Searches page shown in the sources' place, or nil for the sources.
    @State private var widthPage: SearchWidthTVPage?
    /// The runtime whose choices were open last, focused again on the way back.
    @State private var lastLane: SearchWidths.Lane?
    /// Set on the way back from Simultaneous Searches, so its row takes focus rather than the first rule.
    @State private var returnsToWidths = false
    @FocusState private var tvFocus: TVFocus?
    /// The rows focus goes to on arrival: the first rule, or Simultaneous Searches on the way back from its pages.
    private enum TVFocus: Hashable { case rule(SearchSources.Mode), widths }
    #endif

    private var scope: SearchSources { store.searchSources }
    private var origin: URL? { store.subscription?.origin }

    /// The sources a search can ask, by group: shown (a hidden source is never searched) and searchable. Each group lists
    /// all of its own: a source in one of the viewer's groups is in its subscription's too, and both can be ticked from
    /// (owner, 12-20: taking it only once left subscriptions short or missing). `unique` counts each source once.
    private var groups: [SourceGroup] {
        store.sourceGroups(includeHidden: false).compactMap { group in
            // The pinned group stays: pinned built-in sources are only there. Skipping it hid them from this editor — and a
            // switch of the rule rebuilt the list from these groups alone, silently dropping them from search (#4594).
            // Hidden sources are never searched, so their group stays out.
            guard group.kind != .hidden else { return nil }
            var group = group
            var seen = Set<Site.ID>()
            group.sites = group.sites.filter { $0.searchable && seen.insert($0.id).inserted }
            return group.sites.isEmpty ? nil : group
        }
    }

    /// Every source of `groups` once, for the totals, Select All and the rule.
    private func unique(_ groups: [SourceGroup]) -> [Site] {
        var seen = Set<Site.ID>()
        return groups.flatMap(\.sites).filter { seen.insert($0.id).inserted }
    }

    private func included(_ site: Site) -> Bool { origin.map { scope.includes(site, origin: $0) } ?? true }
    private func set(_ sites: [Site], _ on: Bool) {
        guard let origin else { return }
        scope.set(sites, origin: origin, included: on)
    }
    private func setMode(_ mode: SearchSources.Mode, _ groups: [SourceGroup]) {
        guard let origin else { return }
        // The rule is rebuilt from the sources given, so it must be given every source there is, not
        // only the ones this editor lists (searchable and not hidden): a ticked source the editor
        // doesn't show — hidden, or not searchable — was dropped from search by a switch of the rule,
        // as pinned built-ins once were (#4594). The merged list is that whole universe; a source no
        // longer in it is a new source when it returns, and the new rule decides for it.
        scope.setMode(mode, sites: store.subscription?.sites ?? unique(groups), origin: origin)
    }
    /// The viewer's own drives and media servers, for searching just them (#6859).
    private func driveSites(_ groups: [SourceGroup]) -> [Site] {
        // By the source, not the group: one kept in a group of the viewer's own is still a drive.
        unique(groups).filter(\.isCloudFiles)
    }
    private func onlyDrives(_ groups: [SourceGroup]) {
        guard let origin else { return }
        scope.only(driveSites(groups), origin: origin)
    }
    /// The listening sources among them (#10336): marked music in Use As, or named like one — the same reading
    /// that keeps them out of a title page's search (#2293). The rest are the video sources for this choice.
    private func musicSites(_ groups: [SourceGroup]) -> [Site] {
        guard let origin else { return [] }
        return unique(groups).filter { AudioSources.isCandidate($0, origin: origin) }
    }
    /// Search just the video sources, or just the listening ones, without unticking the other kind by hand:
    /// with many sources, a film search asked every music source too (#10336).
    private func onlyVideo(_ groups: [SourceGroup]) {
        guard let origin else { return }
        let music = Set(musicSites(groups).map(\.id))
        scope.only(unique(groups).filter { !music.contains($0.id) }, origin: origin)
    }
    private func onlyMusic(_ groups: [SourceGroup]) {
        guard let origin else { return }
        scope.only(musicSites(groups), origin: origin)
    }

    private func title(_ mode: SearchSources.Mode) -> String {
        L10n.text(mode == .except ? "Leave Out Unticked" : "Only Ticked")
    }
    /// What the rule does with a source a subscription adds later: the whole difference between the two.
    private func note(_ mode: SearchSources.Mode) -> String {
        L10n.text(mode == .except ? "New sources are searched automatically." : "New sources wait until you tick them.")
    }

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        pageBody
        #endif
    }

    #if os(tvOS)
    /// Two columns, as in Settings: the page, how many sources it asks and Simultaneous Searches on the left, the rule
    /// and the sources on the right. Each group has one Select All / Deselect All beside its name and count, and a
    /// source's tick leads its row. Simultaneous Searches' pages take the sheet's place, and Menu steps back through them.
    private var tvBody: some View {
        Group {
            switch widthPage {
            case nil: tvSources
            case .lanes: SearchWidthTVLanes(returning: lastLane) { lane in lastLane = lane; widthPage = .choices(lane) }
            case .choices(let lane): SearchWidthTVChoices(lane: lane) { widthPage = .lanes }
            }
        }
        // The whole screen: a 1240 × 800 card in the middle of it left a third of the TV empty and the rows small (owner, 12-22).
        .padding(.horizontal, Layout.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackdrop()
        .onExitCommand {
            switch widthPage {
            case .choices: widthPage = .lanes
            case .lanes: widthPage = nil; returnsToWidths = true
            case nil: dismiss()
            }
        }
        #if DEBUG
        // `-qaSearchWidthPage entry|lanes|python|javascript|node|java` opens Simultaneous Searches' pages, or focuses its row.
        .onAppear {
            guard let page = UserDefaults.standard.string(forKey: "qaSearchWidthPage") else { return }
            if let lane = SearchWidths.Lane(rawValue: page) { widthPage = .choices(lane) }
            else if page == "lanes" { widthPage = .lanes }
            else { returnsToWidths = true }
        }
        #endif
    }

    /// The page's name, its note and how many sources it asks across the top; the rule and Simultaneous Searches under it;
    /// then each group, its sources two to a line.
    private var tvSources: some View {
        let groups = groups
        let all = unique(groups)
        return ScrollView {
          VStack(alignment: .leading, spacing: 48) {
            tvSummary(on: all.count(where: included), total: all.count, groups: groups)
            TVSettingsColumns {
                ForEach(SearchSources.Mode.allCases, id: \.self) { mode in
                    Button { setMode(mode, groups) } label: {
                        TVSettingsRowLabel(title: title(mode), detail: note(mode)) {
                            if scope.mode == mode { Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold)) }
                        }
                    }
                    .glassRow()
                    .focused($tvFocus, equals: .rule(mode))
                    .accessibilityAddTraits(scope.mode == mode ? [.isSelected] : [])
                }
                // How the search asks them, a step away rather than under every source (#6285).
                SearchWidthTVEntry { lastLane = nil; widthPage = .lanes }
                    .focused($tvFocus, equals: .widths)
            }
            ForEach(groups) { group in tvGroup(group) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .glassRowInsets()
          .padding(.top, 20).padding(.bottom, 60)
        }
        .scrollClipDisabled()
        .tvFocusSection()
        // The first rule, as before Simultaneous Searches joined the left column; its row again on the way back from it.
        .defaultFocus($tvFocus, returnsToWidths ? .widths : .rule(SearchSources.Mode.allCases[0]))
        .onAppear { if returnsToWidths { Task { @MainActor in tvFocus = .widths; returnsToWidths = false } } }
    }

    private func tvSummary(on: Int, total: Int, groups: [SourceGroup]) -> some View {
        HStack(alignment: .center, spacing: 28) {
            Image(systemName: "checklist").font(.system(size: 46, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 104, height: 104)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Sources to Search")).font(.system(size: 48, weight: .bold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.text("Ticked sources are searched. Hidden sources are never searched."))
                    .font(.system(size: 25)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 40)
            VStack(alignment: .trailing, spacing: 14) {
                Text(L10n.text("Searching %@ of %@ sources", "\(on)", "\(total)"))
                    .font(.system(size: 29, weight: .semibold)).monospacedDigit().lineLimit(1)
                if !driveSites(groups).isEmpty {
                    Button(L10n.text("Only My Drives")) { onlyDrives(groups) }
                        .font(.system(size: 25, weight: .medium))
                        .glassPill()
                        .accessibilityIdentifier("search.sources.onlyDrives")
                }
                let music = musicSites(groups)
                if !music.isEmpty, music.count < total {
                    HStack(spacing: 14) {
                        Button(L10n.text("Only Video Sources")) { onlyVideo(groups) }
                            .font(.system(size: 25, weight: .medium))
                            .glassPill()
                            .accessibilityIdentifier("search.sources.onlyVideo")
                        Button(L10n.text("Only Music Sources")) { onlyMusic(groups) }
                            .font(.system(size: 25, weight: .medium))
                            .glassPill()
                            .accessibilityIdentifier("search.sources.onlyMusic")
                    }
                }
                if scope.isLimited {
                    Button(L10n.text("Search Every Source")) { scope.reset() }
                        .font(.system(size: 25, weight: .medium))
                        .glassPill()
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 28)
    }

    private func tvGroup(_ group: SourceGroup) -> some View {
        let on = group.sites.count(where: included)
        let allOn = on == group.sites.count
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 14) {
                Text(L10n.text(group.title)).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text("\(on)/\(group.sites.count)").font(.system(size: 24)).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 24)
                // One switch for the group: tick them all, or untick them all once they are.
                Button(L10n.text(allOn ? "Deselect All" : "Select All")) { set(group.sites, !allOn) }
                    .font(.system(size: 22, weight: .medium))
                    .glassPill()
            }
            .padding(.leading, 28)
            .padding(.bottom, 8)
            TVSettingsColumns { ForEach(group.sites) { site in
                let searched = included(site)
                let label = SourceLabel(site.name)
                Button { set([site], !searched) } label: {
                    HStack(spacing: 22) {
                        Image(systemName: searched ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 32))
                            .foregroundStyle(searched ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        TVSettingsRowLabel(title: label.parts[0], detail: label.parts.count > 1 ? label.parts.dropFirst().joined(separator: " · ") : nil)
                            .foregroundStyle(searched ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    }
                }
                .glassRow()
                .accessibilityValue(L10n.text(searched ? "On" : "Not Searched"))
                .accessibilityAddTraits(searched ? [.isSelected] : [])
                .accessibilityIdentifier("search.sources.row." + site.key)
            } }
        }
    }
    #else
    private var pageBody: some View {
        let groups = groups
        let all = unique(groups)
        let onCount = all.count(where: included)
        let needle = query.trimmingCharacters(in: .whitespaces)
        // By name, pinyin or initials, as on the Sources page (#4801).
        let shown = groups.matching(needle)
        return VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    savedGroupsCard
                        .padding(.bottom, 22)
                    modeCard(groups)
                        .padding(.bottom, 22)
                    summaryRow(all: all, on: onCount, groups: groups)
                        .padding(.bottom, 10)
                    filterField
                        .padding(.bottom, 14)
                    if shown.isEmpty {
                        emptyState(searching: !needle.isEmpty)
                    }
                    VStack(spacing: 10) {
                        ForEach(shown) { group in groupCard(group) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                .padding(.bottom, 24)
            }
            // The page under the fixed title stops at its edge: scrolled up, the cards ran on under the title and
            // its subtitle (the Mac draws a scroll view's content past its top otherwise).
            .clipped()
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { if groups.count == 1 { expanded = Set(groups.map(\.id)) } }
        .alert(L10n.text("New Search Group"), isPresented: $namingGroup) {
            TextField(L10n.text("Group Name"), text: $groupName)
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Save")) { scope.saveGroup(named: groupName) }
        } message: {
            Text(L10n.text("The sources ticked now are kept as this group. Tap the group later to search just them again."))
        }
        .alert(L10n.text("Rename"), isPresented: Binding(
            get: { renamingGroup != nil },
            set: { if !$0 { renamingGroup = nil } }
        )) {
            TextField(L10n.text("Group Name"), text: $groupName)
            Button(L10n.text("Cancel"), role: .cancel) { renamingGroup = nil }
            Button(L10n.text("Save")) {
                if let group = renamingGroup { scope.renameGroup(group.id, to: groupName) }
                renamingGroup = nil
            }
        }
        #if os(iOS)
        .background { Backdrop().ignoresSafeArea() }
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 540, height: 680)
        #endif
    }

    private var header: some View {
        // The subtitle has the page's whole width under the title and Done, so it is never cut short beside the button.
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                Text(L10n.text("Sources to Search")).font(.title2.weight(.bold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button { dismiss() } label: { Text(L10n.text("Done")).fontWeight(.semibold).padding(.horizontal, 6) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .appControlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("search.sources.done")
            }
            Text(L10n.text("Ticked sources are searched. Hidden sources are never searched."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 18)
    }

    /// Saved groups (#3404, #6983): a named set of ticks kept for one-tap switching — a 4K group, a
    /// cloud-drive group — instead of re-ticking sources for each kind of search. Tapping one applies it;
    /// the ticks below then show (and can still change) what it searches.
    private var savedGroupsCard: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(scope.groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider().padding(.leading, 46) }
                savedGroupRow(group)
            }
            if !scope.groups.isEmpty { Divider().padding(.leading, 46) }
            Button {
                groupName = ""
                namingGroup = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                        .foregroundStyle(Brand.accent)
                        .frame(width: 24)
                    Text(L10n.text("Save Current Ticks as a Group"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("search.sources.groups.new")
        }
        .background(shape.fill(Color.primary.opacity(0.05)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        .clipShape(shape)
    }

    private func savedGroupRow(_ group: SearchSources.SavedGroup) -> some View {
        let current = scope.isCurrent(group)
        return HStack(spacing: 10) {
            Button { scope.apply(group) } label: {
                HStack(spacing: 10) {
                    Image(systemName: current ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.tertiary))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Text(group.mode == .only
                             ? L10n.text("%lld sources", group.keys.count)
                             : L10n.text("All but %lld sources", group.keys.count))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? [.isSelected, .isButton] : .isButton)
            .accessibilityIdentifier("search.sources.groups." + SourceLists.accessibilityID(group.id))
            Menu {
                Button { scope.updateGroup(group.id) } label: {
                    Label(L10n.text("Update to Current Ticks"), menuIcon: "arrow.clockwise")
                }
                Button {
                    groupName = group.name
                    renamingGroup = group
                } label: {
                    Label(L10n.text("Rename"), menuIcon: "pencil")
                }
                Button(role: .destructive) { scope.deleteGroup(group.id) } label: {
                    Label(L10n.text("Delete"), menuIcon: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Edit") + " " + group.name)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    /// The rule, as two rows of one card shaped like the subscription cards below: a round tick, its name, and what
    /// it does with a source a subscription adds later, the whole difference between the two.
    private func modeCard(_ groups: [SourceGroup]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(SearchSources.Mode.allCases.enumerated()), id: \.element) { index, mode in
                if index > 0 { Divider().padding(.leading, 46) }
                modeRow(mode, groups)
            }
        }
        .background(shape.fill(Color.primary.opacity(0.05)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        .clipShape(shape)
    }

    private func modeRow(_ mode: SearchSources.Mode, _ groups: [SourceGroup]) -> some View {
        let selected = scope.mode == mode
        return Button { if !selected { setMode(mode, groups) } } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(mode)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(note(mode)).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("search.sources.mode." + mode.rawValue)
    }

    /// How many sources a search asks, and the two ticks for all of them in a small menu beside it.
    private func summaryRow(all: [Site], on: Int, groups: [SourceGroup]) -> some View {
        HStack(spacing: 8) {
            Text(L10n.text("Searching %@ of %@ sources", "\(on)", "\(all.count)"))
                .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                Button { set(all, true) } label: { Label(L10n.text("Select All"), menuIcon: "checkmark.circle") }
                    .disabled(on == all.count)
                    .accessibilityIdentifier("search.sources.all")
                Button { set(all, false) } label: { Label(L10n.text("Deselect All"), menuIcon: "circle") }
                    .disabled(on == 0)
                    .accessibilityIdentifier("search.sources.none")
                if !driveSites(groups).isEmpty {
                    Button { onlyDrives(groups) } label: { Label(L10n.text("Only My Drives"), menuIcon: "internaldrive") }
                        .accessibilityIdentifier("search.sources.onlyDrives")
                }
                let music = musicSites(groups)
                if !music.isEmpty, music.count < all.count {
                    Button { onlyVideo(groups) } label: { Label(L10n.text("Only Video Sources"), menuIcon: "film") }
                        .accessibilityIdentifier("search.sources.onlyVideo")
                    Button { onlyMusic(groups) } label: { Label(L10n.text("Only Music Sources"), menuIcon: "music.note") }
                        .accessibilityIdentifier("search.sources.onlyMusic")
                }
            } label: {
                HStack(spacing: 4) {
                    MenuIcon.image("checklist").font(.footnote.weight(.semibold))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).frame(height: 26)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .contentShape(Capsule())
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(L10n.text("Select All") + " / " + L10n.text("Deselect All"))
            .help(L10n.text("Select All") + " / " + L10n.text("Deselect All"))
            .accessibilityIdentifier("search.sources.selectMenu")
        }
    }

    private func emptyState(searching: Bool) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.tertiary)
            Text(L10n.text(searching ? "No Matching Sources" : "No Sources Yet")).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 36)
        .accessibilityElement(children: .combine)
    }

    private var filterField: some View { SourceFilterField(query: $query) }

    /// A subscription (or Recommended, Pinned, ...) as one card: its tick for every source in it, its tile as on the
    /// Sources page, its name, how many of its sources are searched, and its sources under it when opened.
    private func groupCard(_ group: SourceGroup) -> some View {
        let on = group.sites.count(where: included)
        let total = group.sites.count
        let state: SourceTick.State = on == 0 ? .none : on == total ? .all : .some
        // A filter shows what it found, folded or not.
        let folded = query.isEmpty && !expanded.contains(group.id)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let glyph = group.glyph
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                // The whole group at once: ticks them all, or unticks them all once every one is.
                Button { set(group.sites, state != .all) } label: { SourceTick(state: state).padding(.vertical, 4).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text(group.title))
                    .accessibilityValue("\(on)/\(total)")
                    .accessibilityHint(L10n.text(state == .all ? "Deselect All" : "Select All"))
                    .accessibilityIdentifier("search.sources.group." + SourceLists.accessibilityID(group.id))
                Button {
                    withAnimation(.smooth(duration: 0.25)) {
                        if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
                    }
                } label: {
                    HStack(spacing: 10) {
                        GlyphTile(symbol: glyph.symbol, tint: on == 0 ? .secondary : glyph.tint, size: 30)
                        Text(L10n.text(group.title)).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(on == 0 ? Color.secondary : Color.primary)
                        Spacer(minLength: 8)
                        Text("\(on)/\(total)")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(on == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(Brand.accent))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(on == 0 ? Color.primary.opacity(0.07) : Brand.accent.opacity(0.16)))
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(folded ? 0 : 90))
                    }
                    .padding(.vertical, 2)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text(group.title))
                .accessibilityValue("\(on)/\(total)")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("search.sources.expand." + SourceLists.accessibilityID(group.id))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            if !folded {
                Divider().padding(.leading, 12)
                ForEach(Array(group.sites.enumerated()), id: \.element.id) { index, site in
                    if index > 0 { Divider().padding(.leading, 84) }
                    sourceRow(site)
                }
            }
        }
        .background(shape.fill(Color.primary.opacity(0.05)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        .clipShape(shape)
    }

    private func sourceRow(_ site: Site) -> some View {
        let searched = included(site)
        let label = SourceLabel(site.name)
        let health = store.health(of: site)
        // As on the Sources page: its taglines, and "Recommended" for the ones that come with Yingxia.
        let detail = (label.parts.dropFirst() + [site.isBuiltIn && !site.isCloudFiles ? L10n.text("Recommended") : nil].compactMap { $0 })
            .joined(separator: " · ")
        return Button { set([site], !searched) } label: {
            HStack(spacing: 10) {
                SourceTick(state: searched ? .all : .none)
                SourceIcon(site: site, label: label, size: 30).opacity(searched ? 1 : 0.45)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(label.parts[0]).font(.callout.weight(.medium)).lineLimit(1)
                            .foregroundStyle(searched ? Color.primary : Color.secondary)
                        SourceHealthDot(status: health)
                    }
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(searched ? L10n.text("On") : L10n.text("Not Searched"))
        .accessibilityAddTraits(searched ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("search.sources.row." + site.key)
    }
    #endif
}

#if !os(tvOS)
/// A tick box with a third state for a group whose sources are only partly searched.
private struct SourceTick: View {
    enum State { case none, some, all }
    let state: State
    var body: some View {
        Image(systemName: state == .all ? "checkmark.square.fill" : state == .some ? "minus.square.fill" : "square")
            .font(.title3)
            .foregroundStyle(state == .none ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Brand.accent))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}
#endif

#if !os(tvOS)
/// A field that narrows a list of sources by name: Sources to Search's, and the Sources page's (#3668).
struct SourceFilterField: View {
    @Binding var query: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L10n.text("Find a source"), text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Clear"))
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}
#endif

#if os(tvOS)
/// Sources to Search's two columns on the TV, shared with its Simultaneous Searches pages: what the page is on the left,
/// its rows on the right, each a focus section so the remote moves straight across.
struct SearchTVColumns<Summary: View, Rows: View>: View {
    @ViewBuilder var summary: Summary
    @ViewBuilder var rows: Rows
    var body: some View {
        HStack(alignment: .top, spacing: 64) {
            summary
                .frame(width: 330, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 64)
                .tvFocusSection()
            ScrollView {
                VStack(alignment: .leading, spacing: 40) { rows }
                    .glassRowInsets()
                    .padding(.vertical, 48)
            }
            .tvFocusSection()
        }
    }
}

/// The top of a left column: a symbol, an optional caption naming the page above, the page's title and a note.
struct SearchTVHeading: View {
    let symbol: String
    var caption: String? = nil
    let title: String
    var note: String? = nil
    /// Lines the title may wrap to before it shrinks. Two for Simultaneous Searches' pages: "Simultaneous Searches" and
    /// "CatPawOpen (Node.js)" are wider than the column.
    var titleLines = 2
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: symbol).font(.system(size: 60, weight: .medium)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                if let caption { Text(caption).font(.system(size: 24, weight: .medium)).foregroundStyle(.secondary) }
                Text(title).font(.system(size: 46, weight: .bold)).lineLimit(titleLines).minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note {
                Text(note).font(.system(size: 24)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
