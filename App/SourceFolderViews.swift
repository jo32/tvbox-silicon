import SwiftUI
import TVCore

// MARK: The viewer's own source groups (#3670)

extension Store {
    /// The viewer's group a source is in.
    func sourceFolder(of site: Site) -> SourceFolder? {
        subscription.flatMap { sourceFolders.folder(containing: site, origin: $0.origin) }
    }

    /// Into the group `id`, or back to its subscription's group for nil.
    func moveSource(_ site: Site, toFolder id: String?) {
        guard let config = subscription else { return }
        withAnimation(.smooth) { sourceFolders.move(site, origin: config.origin, to: id) }
    }

    /// Moves several sources into the group `id`, or back to their subscriptions for nil (#9248).
    func moveSources(_ sites: [Site], toFolder id: String?) {
        guard let config = subscription, !sites.isEmpty else { return }
        withAnimation(.smooth) { sourceFolders.move(sites, origin: config.origin, to: id) }
    }

    /// Moves every browsable source of the subscription at `address` into the group `id` (#11123).
    @discardableResult
    func moveSubscription(_ address: String, toFolder id: String) -> Bool {
        guard let document = documents[address] else { return false }
        let sites = SourceFolders.groupableSites(in: document)
        guard !sites.isEmpty else { return false }
        withAnimation(.smooth) { sourceFolders.move(sites, origin: document.origin, to: id) }
        return true
    }

    /// A new group, with `site` in it, or empty for nil (made by name, to choose when adding a source). An empty one
    /// needs no subscription yet: it has no source keys for an origin to qualify.
    @discardableResult
    func newSourceFolder(named name: String, with site: Site?) -> String? {
        guard let origin = subscription?.origin ?? (site == nil ? URL(string: "about:blank") : nil) else { return nil }
        return withAnimation(.smooth) { sourceFolders.create(named: name, with: site.map { [$0] } ?? [], origin: origin) }
    }

    /// A subscription whose every source the viewer filed into their own groups: its card gives way to theirs while Hide
    /// Grouped Subscriptions is on (#9935). Its sources' menus still open it.
    func isFiledAway(_ entry: SubscriptionEntry, groups: [SourceGroup]) -> Bool {
        guard let config = subscription else { return false }
        return SubscriptionFiling.away(entry: entry, groups: groups, document: documents[entry.address],
                                       folders: sourceFolders.folders, folderKey: { SourceFolders.key($0, origin: config.origin) })
    }

    /// The addresses of those of `entries` that `isFiledAway`, worked out together.
    func filedAway(_ entries: [SubscriptionEntry], groups: [SourceGroup]) -> Set<String> {
        guard let config = subscription else { return [] }
        return SubscriptionFiling.awayAddresses(entries: entries, groups: groups, documents: documents, folders: sourceFolders.folders,
                                                folderKey: { SourceFolders.key($0, origin: config.origin) })
    }
}

/// Naming a group: a new one (with the source it was made for) or one being renamed.
enum SourceFolderNaming: Identifiable {
    case new(Site?)
    case rename(SourceFolder)
    var id: String {
        switch self {
        case .new(let site): "new." + (site?.id ?? "")
        case .rename(let folder): "rename." + folder.id
        }
    }
}

/// In a source's menu: the viewer's groups to move it to, a new one, or back to its subscription.
struct SourceFolderMenu: View {
    @Environment(Store.self) private var store
    let site: Site
    /// Asks for a new group's name.
    let newFolder: (Site) -> Void
    var body: some View {
        let current = store.sourceFolder(of: site)
        #if os(tvOS)
        // Apple TV's menus don't nest: one row per group.
        items(current)
        #else
        Menu { items(current) } label: { Label(L10n.text("Add to Group"), menuIcon: "folder") }
            .accessibilityIdentifier("source.group." + site.key)
        #endif
    }

    @ViewBuilder private func items(_ current: SourceFolder?) -> some View {
        ForEach(store.sourceFolders.folders.filter { $0.id != current?.id }) { folder in
            Button { store.moveSource(site, toFolder: folder.id) } label: {
                Label(L10n.text("Move to “%@”", folder.name), menuIcon: "folder")
            }
        }
        Button { newFolder(site) } label: { Label(L10n.text("New Group…"), menuIcon: "folder.badge.plus") }
            .accessibilityIdentifier("source.newGroup." + site.key)
        if current != nil {
            Button { store.moveSource(site, toFolder: nil) } label: {
                Label(L10n.text("Remove from Group"), menuIcon: "folder.badge.minus")
            }
        }
    }
}

/// Add Sources, Rename, Move Up or Down and Delete for a group, in its card's or chip's menu. Add Sources opens a sheet,
/// which never settles over a pushed Apple TV page (#272): there sources move in one at a time, from their own menus.
struct SourceFolderActions: View {
    @Environment(Store.self) private var store
    let folder: SourceFolder
    var add: ((SourceFolder) -> Void)? = nil
    let rename: (SourceFolder) -> Void
    var body: some View {
        #if !os(tvOS)
        if let add {
            Button { add(folder) } label: { Label(L10n.text("Add Sources…"), menuIcon: "plus") }
                .accessibilityIdentifier("sources.group.add")
        }
        #endif
        // The whole group on or off at once (#7627): partly hidden counts as shown, so the tap
        // hides the rest; all hidden, it shows them all again. "Everywhere": a source in a group is the same one its
        // subscription lists, so it leaves search and Watch Now too.
        let groupSites = store.sourceGroups(includeHidden: true).first { $0.folderID == folder.id }?.sites ?? []
        if !groupSites.isEmpty, let origin = store.subscription?.origin {
            let allHidden = groupSites.allSatisfy { store.hiddenSources.contains($0, origin: origin) }
            Button {
                withAnimation(.smooth) { store.hiddenSources.setHidden(groupSites, origin: origin, hidden: !allHidden) }
            } label: {
                Label(L10n.text(allHidden ? "Show These Sources Everywhere" : "Hide These Sources Everywhere"),
                      menuIcon: allHidden ? "eye" : "eye.slash")
            }
            .accessibilityIdentifier("sources.group.hideAll")
        }
        Button { rename(folder) } label: { Label(L10n.text("Rename Group…"), menuIcon: "pencil") }
        // Groups line up as the viewer puts them (#7545), as subscriptions do from their cards' menus; Apple TV
        // included, as these are plain buttons.
        let folders = store.sourceFolders.folders
        if folders.count > 1, let index = folders.firstIndex(where: { $0.id == folder.id }) {
            Button { withAnimation(.smooth) { store.sourceFolders.move(folder.id, by: -1) } } label: {
                Label(L10n.text("Move Up"), menuIcon: "arrow.up")
            }
            .disabled(index == 0)
            Button { withAnimation(.smooth) { store.sourceFolders.move(folder.id, by: 1) } } label: {
                Label(L10n.text("Move Down"), menuIcon: "arrow.down")
            }
            .disabled(index == folders.count - 1)
            Button { withAnimation(.smooth) { store.sourceFolders.move(folder.id, by: -Int.max) } } label: {
                Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line")
            }
            .disabled(index == 0)
        }
        // Deleting a group loses nothing: its sources go back to their subscriptions, so it asks no question.
        Button(role: .destructive) { withAnimation(.smooth) { store.sourceFolders.delete(folder.id) } } label: {
            Label(L10n.text("Delete Group"), menuIcon: "trash")
        }
    }
}

#if !os(tvOS)
/// Sources picked to go into a group at once: every source once, leaving out the ones already in it, with a search,
/// Select All and the sources of one-source subscriptions (a .py or .js added on its own). A turned-off
/// subscription's sources are listed too (#7886). Nothing moves until Add.
struct SourceFolderPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let folder: SourceFolder
    @State private var selected = Set<String>()
    @State private var query = ""
    /// Organizing a long list: what stays listed is what is still ungrouped (#11564). Off unless turned on,
    /// as a source in another group can still be moved here from this list.
    @State private var hidesGrouped = false
    /// Groups opened, by group id. Every group starts folded (#8080): a subscription can list hundreds of
    /// sources, and open lists buried the groups below the first under hundreds of rows to scroll past;
    /// each header still shows how many of its sources are ticked, and Select All beside it ticks them
    /// without opening it. A lone group starts open, as there is nothing below it to reach, and a search
    /// shows what it found, folded or not.
    @State private var expanded = Set<String>()

    /// The sources that can go in, under their groups: the turned-on subscriptions' as the Sources page groups
    /// them, then each turned-off subscription's own (#7886). A turned-off source shows nowhere else, so without
    /// its section here it could not be filed at all until its subscription was turned back on; filing it now
    /// only records its key, and it joins the group when the subscription returns. Its saved copy is already
    /// loaded (`Store.documents` keeps every subscription's), so nothing is fetched. The copy's sources carry
    /// no provenance — the merge sets that — so each is given its own subscription's, or its key would be
    /// qualified by whichever subscription happens to be merged first and match nothing later. Built-in sources
    /// stay out: they belong to Recommended while their subscription is on, under a different key.
    private var groups: [SourceGroup] {
        guard let target = store.sourceFolders.folder(id: folder.id) else { return [] }
        let alreadyIn = store.sourceFolderKeys(target.id)
        let grouped = hidesGrouped ? Set(store.sourceFolders.folders.flatMap { store.sourceFolderKeys($0.id) }) : []
        // Once per group, not once overall: a source in another of the viewer's groups is in its subscription's too, and
        // both list it (owner, 12-20). Picking it in either picks the same key.
        var seen = Set<String>()
        func keep(_ site: Site) -> Bool {
            let key = key(site)
            return !key.isEmpty && !alreadyIn.contains(key) && !grouped.contains(key) && seen.insert(key).inserted
        }
        var groups = store.sourceGroups(includeHidden: false).compactMap { group -> SourceGroup? in
            var group = group
            seen = []
            group.sites = group.sites.filter(keep)
            return group.sites.isEmpty ? nil : group
        }
        seen = []
        for entry in store.subscriptions where !entry.enabled {
            guard let document = store.documents[entry.address] else { continue }
            let sites = document.sites.compactMap { site -> Site? in
                guard !site.isBuiltIn, !site.hidden, site.canBrowse(jarURL: document.spiderURL) else { return nil }
                var site = site
                site.provenance = SourceProvenance(origin: document.origin, spider: document.spiderURL)
                return keep(site) ? site : nil
            }
            if !sites.isEmpty {
                groups.append(SourceGroup(kind: .subscription(entry.address), title: entry.title, sites: sites))
            }
        }
        return groups
    }

    private func key(_ site: Site) -> String {
        guard let origin = site.provenance?.origin ?? store.subscription?.origin else { return "" }
        return SourceFolders.key(site, origin: origin)
    }

    private var shown: [SourceGroup] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // By name, pinyin or initials, as on the Sources page (#4801).
        return groups.matching(needle)
    }

    var body: some View {
        let visible = shown.flatMap(\.sites).map(key)
        let allSelected = !visible.isEmpty && visible.allSatisfy { selected.contains($0) }
        let singleSources = SubscriptionFiling.singleSourceKeys(entries: store.subscriptions, documents: store.documents)
        let visibleSingles = visible.filter { singleSources.contains($0) }
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let allExpanded = !shown.isEmpty && shown.allSatisfy { expanded.contains($0.id) }
        NavigationStack {
            List {
                Section {
                    Text(L10n.text("Sources in another group will be moved. Hidden sources stay hidden."))
                        .foregroundStyle(.secondary)
                    Text(L10n.text("Sources already in this group aren't listed here."))
                        .foregroundStyle(.secondary)
                    Toggle(L10n.text("Hide Grouped Sources"), isOn: $hidesGrouped)
                        .accessibilityIdentifier("sources.group.picker.hideGrouped")
                        .onChange(of: hidesGrouped) { _, hides in
                            // A ticked source the switch then hides would stay ticked invisibly: Add stayed
                            // lit for sources it no longer moved, and tapping it dismissed having moved
                            // none of them (#11564).
                            if hides { selected.subtract(store.sourceFolders.folders.flatMap { store.sourceFolderKeys($0.id) }) }
                        }
                    TextField(L10n.text("Find a source"), text: $query)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("sources.group.picker.search")
                    let actions = Group {
                        Button(L10n.text(allSelected ? "Deselect All" : "Select All")) {
                            if allSelected { selected.subtract(visible) } else { selected.formUnion(visible) }
                        }
                        .disabled(visible.isEmpty)
                        .accessibilityIdentifier("sources.group.picker.selectAll")
                        Button(L10n.text("Select Single-Source Subscriptions")) { selected.formUnion(visibleSingles) }
                            .disabled(visibleSingles.isEmpty)
                            .accessibilityIdentifier("sources.group.picker.selectSingles")
                        // Beside Select All, where it was asked for (#8080): fold every group away, or open them all.
                        Button(L10n.text(allExpanded ? "Collapse All" : "Expand All")) {
                            withAnimation(.smooth(duration: 0.25)) {
                                if allExpanded { expanded.subtract(shown.map(\.id)) } else { expanded.formUnion(shown.map(\.id)) }
                            }
                        }
                        .disabled(shown.isEmpty || searching)
                        .accessibilityIdentifier("sources.group.picker.expandAll")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack { actions }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading) { actions }.fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.bordered)
                }
                if shown.isEmpty {
                    Text(L10n.text("No sources available")).foregroundStyle(.secondary)
                }
                ForEach(shown) { group in
                    // One subscription can hold dozens of sources: its header ticks or unticks them all (#7625),
                    // as a group's header does in Sources to Search. A search narrows it to the sources shown.
                    let groupKeys = group.sites.map(key)
                    let groupAll = groupKeys.allSatisfy { selected.contains($0) }
                    let ticked = groupKeys.count { selected.contains($0) }
                    let folded = !searching && !expanded.contains(group.id)
                    Section {
                        if !folded {
                            ForEach(group.sites, id: \.id) { site in
                                let id = key(site)
                                let checked = selected.contains(id)
                                Button {
                                    if checked { selected.remove(id) } else { selected.insert(id) }
                                } label: {
                                    HStack {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                                        Text(site.name).foregroundStyle(.primary)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(checked ? [.isSelected] : [])
                                .accessibilityIdentifier("sources.group.picker." + site.key)
                            }
                        }
                    } header: {
                        HStack {
                            // The title folds and unfolds the group (#8080), as a group's header does in
                            // Sources to Search; its count stays, so a folded group still says what it holds
                            // and how much of it is ticked.
                            Button {
                                withAnimation(.smooth(duration: 0.25)) {
                                    if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.bold)).foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(folded ? 0 : 90))
                                    Text(L10n.text(group.title))
                                    Text("\(ticked)/\(group.sites.count)").monospacedDigit().foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(searching)
                            .accessibilityValue("\(ticked)/\(group.sites.count)")
                            .accessibilityIdentifier("sources.group.picker.fold." + SourceLists.accessibilityID(group.id))
                            Spacer()
                            Button(L10n.text(groupAll ? "Deselect All" : "Select All")) {
                                if groupAll { selected.subtract(groupKeys) } else { selected.formUnion(groupKeys) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("sources.group.picker.selectAll." + SourceLists.accessibilityID(group.id))
                        }
                    }
                }
            }
            .onAppear { if shown.count == 1 { expanded = Set(shown.map(\.id)) } }
            .navigationTitle(L10n.text("Add Sources to %@", folder.name))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Add")) { addSelected() }
                        .disabled(selected.isEmpty || store.sourceFolders.folder(id: folder.id) == nil)
                        .accessibilityIdentifier("sources.group.picker.add")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 450)
        #endif
    }

    private func addSelected() {
        let sites = groups.flatMap(\.sites).filter { selected.contains(key($0)) }
        // The fallback origin only qualifies a source with no provenance of its own (a built-in); a turned-off
        // subscription's sources carry theirs, so filing works with every subscription off (#7886).
        guard let origin = store.subscription?.origin ?? sites.first?.provenance?.origin else { return }
        withAnimation(.smooth) { store.sourceFolders.move(sites, origin: origin, to: folder.id) }
        dismiss()
    }
}
#endif

/// The alert that names a new group or renames one. A new group made with no source (Sources › New Group, New Group…
/// in Add a Source) is handed to `created`, so the page that asked can choose it.
struct SourceFolderNamer: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var naming: SourceFolderNaming?
    var created: ((String) -> Void)? = nil
    @State private var name = ""
    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField(L10n.text("Name"), text: $name)
                    .onChange(of: name) { _, value in
                        if value.count > SourceFolders.maxNameLength { name = String(value.prefix(SourceFolders.maxNameLength)) }
                    }
                Button(L10n.text("Cancel"), role: .cancel) {}
                Button(L10n.text(isNew ? "Create" : "Rename"), action: commit)
            } message: {
                if case .new(let site) = naming {
                    Text(site == nil ? L10n.text("Choose it when you add a source, or move sources into it from their menus.")
                         : L10n.text("Sources you add one at a time can share a group instead of each having their own."))
                }
            }
            .onChange(of: naming?.id) {
                if case .rename(let folder) = naming { name = folder.name } else { name = "" }
                #if DEBUG
                if case .new = naming, let typed = UserDefaults.standard.string(forKey: "qaNewGroupName") { name = typed }
                #endif
            }
    }

    private var isNew: Bool { if case .new = naming { true } else { false } }
    private var title: String { L10n.text(isNew ? "New Group" : "Rename Group") }

    private func commit() {
        switch naming {
        case .new(let site):
            if let id = store.newSourceFolder(named: name, with: site) { created?(id) }
        case .rename(let folder): store.sourceFolders.rename(folder.id, to: name)
        case nil: break
        }
        naming = nil
    }
}

extension View {
    func sourceFolderNaming(_ naming: Binding<SourceFolderNaming?>, created: ((String) -> Void)? = nil) -> some View {
        modifier(SourceFolderNamer(naming: naming, created: created))
    }
}
