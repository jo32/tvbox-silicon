import SwiftUI
import TVCore
#if !os(tvOS)
import UniformTypeIdentifiers
#endif

/// Edit Watch Now (#3808): which rows the page shows and in what order, and sources whose home is a row of its own.
/// Opened from the foot of Watch Now; Settings › Watch Now shows the same rows.
struct WatchNowEditor: View {
    var body: some View {
        SettingsPage(title: L10n.text("Edit Watch Now"), symbol: AppSection.home.icon, glassCards: true) {
            WatchNowLayoutGroups()
        }
            .watchNowEditing()
    }
}

extension View {
    /// iPhone and iPad drag rows into place under Edit, as in the Settings app.
    @ViewBuilder func watchNowEditing() -> some View {
        #if os(iOS)
        toolbar { ToolbarItem(placement: .primaryAction) { EditButton().accessibilityIdentifier("watchNow.edit.reorder") } }
        #else
        self
        #endif
    }
}

/// The editor's groups: Up Next, then every row in order with its switch (a section) or Remove (a source), then adding a
/// source. A row moves by dragging under Edit (iPhone, iPad), with its arrows (Mac), or from its menu (everywhere; press
/// and hold on Apple TV).
struct WatchNowLayoutGroups: View {
    @Environment(Store.self) private var store
    /// The source whose categories are being picked for a custom row (#4900).
    @State private var categorySite: Site?
    #if !os(tvOS)
    @State private var importingRex = false
    @State private var rexMessage: String?
    /// An import waiting on the viewer: its search rows would send card titles to a source, so the source is
    /// confirmed (or another chosen) before anything is added.
    @State private var pendingRex: RexImportPending?
    #endif

    var body: some View {
        let layout = store.watchNowLayout
        let config = store.subscription
        let sites = config.map { store.watchNowSites($0) } ?? [:]
        // Rows whose source isn't in the subscription now are kept, unseen, after the rest.
        let all = layout.rows(sections: HomeSection.rowIDs)
        let site: (String) -> Site? = { id in
            sites[id] ?? WatchNowLayout.parseCustom(id).flatMap { sites[$0.sourceRow] }
        }
        let rows = all.filter { HomeSection(rawValue: $0) != nil || site($0) != nil }
        let unseen = all.filter { HomeSection(rawValue: $0) == nil && site($0) == nil }
        let save: ([String]) -> Void = { layout.reorder($0 + unseen) }
        SettingsGroup(footer: L10n.text("Up Next fills the top of Watch Now with what you were watching last.")) {
            HomeSectionToggle(section: .upNext)
        }
        SettingsGroup(title: L10n.text("Rows"), footer: footer) {
            ForEach(rows, id: \.self) { id in
                WatchNowLayoutRow(id: id, site: site(id), rows: rows, save: save)
                    #if os(iOS)
                    .deleteDisabled(HomeSection(rawValue: id) != nil)
                    #endif
            }
            #if !os(tvOS)
            .onMove { save(RowOrder.move(rows, fromOffsets: $0, toOffset: $1)) }
            #endif
            #if os(iOS)
            .onDelete { offsets in save(rows.enumerated().filter { !offsets.contains($0.offset) || HomeSection(rawValue: $0.element) != nil }.map(\.element)) }
            #endif
        }
        if let config {
            SettingsGroup(footer: L10n.text("A source's row shows the picks on its home page. Its name opens the source.")) {
                SettingsLinkRow(symbol: "plus", tint: .green, title: L10n.text("Add a Source's Row")) {
                    SitesView(pick: { site in
                        if !layout.contains(site, origin: config.origin) { layout.toggle(site, origin: config.origin, sections: HomeSection.rowIDs) }
                    }, pickable: store.recommendationSites(config).filter { !layout.contains($0, origin: config.origin) },
                       pickTitle: L10n.text("Add a Source's Row"))
                }
                .accessibilityIdentifier("watchNow.edit.addSource")
                SettingsLinkRow(symbol: "rectangle.stack.fill", tint: .indigo, title: L10n.text("Add a Category Row")) {
                    #if os(tvOS)
                    SettingsPage(title: L10n.text("Add a Category Row"), symbol: "rectangle.stack.fill") {
                        SettingsGroup {
                            ForEach(store.recommendationSites(config)) { site in
                                TVSettingsLink(title: site.name) { WatchNowCategoryPicker(site: site, config: config) }
                            }
                        }
                    }
                    #else
                    SitesView(pick: { categorySite = $0 },
                              pickable: store.recommendationSites(config),
                              pickTitle: L10n.text("Add a Category Row"))
                    #endif
                }
                .accessibilityIdentifier("watchNow.edit.addCategory")
                #if !os(tvOS)
                Button { importingRex = true } label: {
                    FormLabel(symbol: "square.and.arrow.down", tint: .purple, title: L10n.text("Import a Rex Home Package")).foregroundStyle(.primary)
                }
                .accessibilityIdentifier("watchNow.edit.importRex")
                #endif
            }
            #if !os(tvOS)
            .sheet(item: $categorySite) { site in
                NavigationStack { WatchNowCategoryPicker(site: site, config: config) }
            }
            .fileImporter(isPresented: $importingRex,
                          allowedContentTypes: [UTType(filenameExtension: "rex") ?? .data, .json]) { result in
                guard case .success(let url) = result else { return }
                Task { await importRex(url, config: config) }
            }
            .alert(L10n.text("Import a Rex Home Package"),
                   isPresented: Binding { rexMessage != nil } set: { if !$0 { rexMessage = nil } }) {
                Button(L10n.text("OK")) { rexMessage = nil }
            } message: { Text(rexMessage ?? "") }
            .sheet(item: $pendingRex) { pending in
                RexImportConfirmation(pending: pending,
                                      onAdd: { chosen in
                                          pendingRex = nil
                                          Task { @MainActor in applyRex(pending, searchSource: chosen) }
                                      },
                                      onCancel: { pendingRex = nil })
            }
            #endif
        }
    }

    #if !os(tvOS)
    /// A Rex home package's cards become rows after the ones already there (#4900): a card for a source the viewer
    /// has, titled with one of its categories, becomes that category's row; another titled card becomes the source
    /// searched for its title. The package's script and templates are never read or run.
    @MainActor private func importRex(_ url: URL, config: Subscription) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // The file's size is checked before it is read, and the package's expansion is capped in `RexHome.parse`.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        guard let size, size <= RexHome.fileLimit,
              let data = try? Data(contentsOf: url), data.count <= RexHome.fileLimit,
              let package = try? RexHome.parse(data) else {
            rexMessage = L10n.text("That file is not a Rex home package.")
            return
        }
        let sites = store.orderedSites(config)
        // Categories only for the sources the package names, so importing asks at most a source or two.
        let named = Set(package.cards.flatMap { [$0.widgetName.lowercased(), $0.widgetID.lowercased()] })
        var sources: [RexHomeMapping.Source] = []
        for site in sites {
            var categories: [(id: String, name: String)] = []
            if named.contains(site.name.lowercased()) || named.contains(site.key.lowercased()) {
                let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
                categories = (try? await client.recommendationPage().categories.map { (id: $0.id, name: $0.name) }) ?? []
            }
            sources.append(RexHomeMapping.Source(name: site.name, key: site.key, categories: categories))
        }
        let mapped = RexHomeMapping.rows(for: package, sources: sources)
        let pending = RexImportPending(title: package.title.isEmpty ? url.lastPathComponent : package.title,
                                       rows: mapped.rows, skipped: mapped.skipped, sites: sites, config: config)
        // A search row sends its card's title to the matched source as a search when it loads. That source was
        // matched by name alone, so the viewer confirms it — or picks another — before the rows are added.
        // Category and source rows send nothing of the package's, and are added straight away.
        if pending.searchRows.isEmpty {
            applyRex(pending, searchSource: nil)
        } else {
            pendingRex = pending
        }
    }

    /// Adds a confirmed import's rows, of every kind in the package's order. `searchSource`, when the viewer
    /// chose one, takes the search rows instead of the source they were matched to; the category and source
    /// rows stay with theirs.
    @MainActor private func applyRex(_ pending: RexImportPending, searchSource: String?) {
        var rows: [String] = []
        for row in pending.rows {
            switch row {
            case .source(let key):
                if let site = pending.sites.first(where: { $0.key == key }) {
                    rows.append(WatchNowLayout.row(site, origin: pending.config.origin))
                }
            case .custom(let key, let kind, let value, let title):
                let key = kind == .search ? (searchSource ?? key) : key
                if let site = pending.sites.first(where: { $0.key == key }) {
                    rows.append(WatchNowLayout.customRow(site, origin: pending.config.origin,
                                                         kind: kind, value: value, title: title))
                }
            }
        }
        let added = store.watchNowLayout.addRows(rows, sections: HomeSection.rowIDs)
        rexMessage = String(format: L10n.text("Added %d rows from %@. %d cards had no source or row to become."),
                            added, pending.title, pending.skipped)
    }
    #endif

    private var footer: String {
        #if os(tvOS)
        L10n.text("Press and hold a row to move it or take it off. A section you switch off only leaves Watch Now.")
        #elseif os(macOS)
        L10n.text("Drag a row, or use its arrows, to move it. A section you switch off only leaves Watch Now.")
        #else
        L10n.text("Tap Edit to drag rows into place. A section you switch off only leaves Watch Now.")
        #endif
    }
}

/// One row of the editor: a section's switch, or a source's name with Remove; its menu moves it.
private struct WatchNowLayoutRow: View {
    @Environment(Store.self) private var store
    #if os(iOS)
    /// Under Edit the list's own delete control removes a source; its button here would be a second one.
    @Environment(\.editMode) private var editMode
    private var editing: Bool { editMode?.wrappedValue.isEditing == true }
    #else
    private let editing = false
    #endif
    let id: String
    let site: Site?
    let rows: [String]
    let save: ([String]) -> Void

    var body: some View {
        Group {
            if let section = HomeSection(rawValue: id) {
                #if os(macOS)
                HStack(spacing: 10) { HomeSectionToggle(section: section); arrows }
                #else
                HomeSectionToggle(section: section)
                #endif
            } else if let custom = WatchNowLayout.parseCustom(id), let site {
                customRow(custom, site)
            } else if let site {
                source(site)
            }
        }
        .contextMenu { menu }
    }

    @ViewBuilder private func source(_ site: Site) -> some View {
        #if os(tvOS)
        TVSettingsAction(title: site.name, value: L10n.text("Picks from this source")) {}
            .accessibilityIdentifier("watchNow.edit.source." + site.key)
        #else
        HStack(spacing: 10) {
            FormLabel(symbol: "rectangle.stack.fill", tint: .indigo, title: site.name, subtitle: L10n.text("Picks from this source"))
            Spacer(minLength: 8)
            #if os(macOS)
            arrows
            #endif
            if !editing {
                Button { save(rows.filter { $0 != id }) } label: {
                    Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.text("Remove from Watch Now"))
            }
        }
        .accessibilityIdentifier("watchNow.edit.source." + site.key)
        #endif
    }

    @ViewBuilder private func customRow(_ custom: WatchNowLayout.CustomRow, _ site: Site) -> some View {
        #if os(tvOS)
        TVSettingsAction(title: custom.title, value: site.name) {}
            .accessibilityIdentifier("watchNow.edit.custom." + site.key)
        #else
        HStack(spacing: 10) {
            FormLabel(symbol: custom.kind == .search ? "magnifyingglass" : "rectangle.stack.fill", tint: .indigo,
                      title: custom.title, subtitle: site.name)
            Spacer(minLength: 8)
            #if os(macOS)
            arrows
            #endif
            if !editing {
                Button { save(rows.filter { $0 != id }) } label: {
                    Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.text("Remove from Watch Now"))
            }
        }
        .accessibilityIdentifier("watchNow.edit.custom." + site.key)
        #endif
    }

    @ViewBuilder private var menu: some View {
        let index = rows.firstIndex(of: id) ?? 0
        Button { save(RowOrder.step(rows, id, by: -1)) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
            .disabled(index == 0)
        Button { save(RowOrder.step(rows, id, by: 1)) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
            .disabled(index == rows.count - 1)
        if site != nil || WatchNowLayout.isCustom(id) {
            Button(role: .destructive) { save(rows.filter { $0 != id }) } label: {
                Label(L10n.text("Remove from Watch Now"), menuIcon: "rectangle.stack.badge.minus")
            }
        }
    }

    #if os(macOS)
    private var arrows: some View {
        let index = rows.firstIndex(of: id) ?? 0
        return HStack(spacing: 2) {
            Button { save(RowOrder.step(rows, id, by: -1)) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0).help(L10n.text("Move Up"))
            Button { save(RowOrder.step(rows, id, by: 1)) } label: { Image(systemName: "chevron.down") }
                .disabled(index == rows.count - 1).help(L10n.text("Move Down"))
        }
        .buttonStyle(.borderless)
    }
    #endif
}

/// Picking a source's categories as Watch Now rows (#4900): each tap adds that category under its own name, in the
/// order tapped, and the check shows the ones already there. The sheet stays open for the next one.
private struct WatchNowCategoryPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let site: Site
    let config: Subscription
    @State private var categories: [TVCore.Category]?
    @State private var failed = false

    var body: some View {
        Group {
            SettingsPage(title: site.name, symbol: "rectangle.stack.fill", glassCards: true) {
                SettingsGroup(footer: L10n.text("Each category becomes a row of Watch Now under its own name. Rows can be reordered or removed in Edit Watch Now.")) {
                    if let categories {
                        if categories.isEmpty {
                            Text(L10n.text("This source has no categories to add.")).foregroundStyle(.secondary)
                        }
                        ForEach(categories) { category in
                            let row = WatchNowLayout.customRow(site, origin: config.origin, kind: .category,
                                                               value: category.id, title: category.name)
                            let added = store.watchNowLayout.containsCustom(row)
                            let toggle = {
                                if added { store.watchNowLayout.remove(row) }
                                else { store.watchNowLayout.addCustom([row], sections: HomeSection.rowIDs) }
                            }
                            #if os(tvOS)
                            TVSettingsAction(title: category.name, value: added ? "✓" : nil, action: toggle)
                                .accessibilityAddTraits(added ? .isSelected : [])
                            #else
                            Button(action: toggle) {
                                HStack(spacing: 10) {
                                    FormLabel(symbol: "rectangle.stack.fill", tint: .indigo, title: category.name)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    if added { Image(systemName: "checkmark").foregroundStyle(.green) }
                                }
                            }
                            .accessibilityIdentifier("watchNow.edit.category." + category.id)
                            #endif
                        }
                    } else if failed {
                        Text(L10n.text("This source's categories could not be loaded.")).foregroundStyle(.secondary)
                        SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Retry")) { Task { await load() } }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                }
            }
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Done")) { dismiss() }
                }
            }
            #endif
        }
        .task { await load() }
    }

    private func load() async {
        failed = false
        let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
        do { categories = try await client.recommendationPage().categories }
        catch { failed = true }
    }
}

#if !os(tvOS)
/// A Rex import mapped onto the viewer's sources, waiting for its search rows' source to be confirmed.
struct RexImportPending: Identifiable {
    let id = UUID()
    let title: String
    let rows: [RexHomeRow]
    let skipped: Int
    let sites: [Site]
    let config: Subscription

    /// The rows that would send a card's title to a source as a search: that source's key, and the title.
    var searchRows: [(key: String, title: String)] {
        rows.compactMap { row in
            guard case .custom(let key, .search, _, let title) = row else { return nil }
            return (key, title)
        }
    }
    /// The sources the search rows were matched to, in the order their titles appear.
    var searchSources: [Site] {
        var seen = Set<String>()
        return searchRows.compactMap { search in
            guard seen.insert(search.key).inserted else { return nil }
            return sites.first { $0.key == search.key }
        }
    }
}

/// Confirming a Rex import whose cards become searches: the titles, the source they would be sent to, and —
/// when they were all matched to one source — the choice of another. The wording names the destination as
/// chosen, so picking another source changes what the sheet says the titles will be sent to. Nothing is
/// added until Add.
private struct RexImportConfirmation: View {
    let pending: RexImportPending
    /// The source key the search rows go to; nil keeps each row's matched source.
    let onAdd: (String?) -> Void
    let onCancel: () -> Void
    @State private var chosenKey: String

    init(pending: RexImportPending, onAdd: @escaping (String?) -> Void, onCancel: @escaping () -> Void) {
        self.pending = pending
        self.onAdd = onAdd
        self.onCancel = onCancel
        _chosenKey = State(initialValue: pending.searchSources.count == 1 ? pending.searchSources[0].key : "")
    }

    /// Where one search row's title would be sent: the chosen source when there is a choice, else the
    /// source that row was matched to.
    private func destination(of search: (key: String, title: String)) -> String? {
        let key = pending.searchSources.count == 1 ? chosenKey : search.key
        return pending.sites.first { $0.key == key }?.name
    }
    /// Every destination the titles would be sent to, as chosen.
    private var destinations: String {
        if pending.searchSources.count == 1 {
            return pending.sites.first { $0.key == chosenKey }?.name ?? pending.searchSources[0].name
        }
        return pending.searchSources.map(\.name).joined(separator: ", ")
    }

    var body: some View {
        NavigationStack {
            SettingsPage(title: L10n.text("Import a Rex Home Package"), symbol: "square.and.arrow.down", glassCards: true) {
                SettingsGroup(footer: String(format: L10n.text("%d card titles will be sent as searches to %@ when these rows load. Nothing is added until you confirm."),
                                             pending.searchRows.count, destinations)) {
                    if pending.searchSources.count == 1 {
                        Picker(L10n.text("Source"), selection: $chosenKey) {
                            ForEach(pending.sites, id: \.key) { site in
                                Text(site.name).tag(site.key)
                            }
                        }
                        .accessibilityIdentifier("watchNow.edit.importRex.source")
                    }
                    ForEach(Array(pending.searchRows.enumerated()), id: \.offset) { _, search in
                        FormLabel(symbol: "magnifyingglass", tint: .indigo, title: search.title,
                                  subtitle: destination(of: search))
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Add")) { onAdd(chosenKey.isEmpty ? nil : chosenKey) }
                        .accessibilityIdentifier("watchNow.edit.importRex.add")
                }
            }
        }
    }
}
#endif
