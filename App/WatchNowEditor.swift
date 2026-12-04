import SwiftUI
import TVCore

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

    var body: some View {
        let layout = store.watchNowLayout
        let config = store.subscription
        let sites = config.map { store.watchNowSites($0) } ?? [:]
        // Rows whose source isn't in the subscription now are kept, unseen, after the rest.
        let all = layout.rows(sections: HomeSection.rowIDs)
        let rows = all.filter { HomeSection(rawValue: $0) != nil || sites[$0] != nil }
        let unseen = all.filter { HomeSection(rawValue: $0) == nil && sites[$0] == nil }
        let save: ([String]) -> Void = { layout.reorder($0 + unseen) }
        SettingsGroup(footer: L10n.text("Up Next fills the top of Watch Now with what you were watching last.")) {
            HomeSectionToggle(section: .upNext)
                .settingsCardRow()
        }
        SettingsGroup(title: L10n.text("Rows"), footer: footer) {
            ForEach(Array(rows.enumerated()), id: \.element) { index, id in
                WatchNowLayoutRow(id: id, site: sites[id], rows: rows, save: save)
                    .settingsCardRow()
                    .overlay(alignment: .top) {
                        if index > 0 { SettingsCardDivider() }
                    }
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
                .settingsCardRow()
            }
        }
    }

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

    @ViewBuilder private var menu: some View {
        let index = rows.firstIndex(of: id) ?? 0
        Button { save(RowOrder.step(rows, id, by: -1)) } label: { Label(L10n.text("Move Up"), systemImage: "arrow.up") }
            .disabled(index == 0)
        Button { save(RowOrder.step(rows, id, by: 1)) } label: { Label(L10n.text("Move Down"), systemImage: "arrow.down") }
            .disabled(index == rows.count - 1)
        if site != nil {
            Button(role: .destructive) { save(rows.filter { $0 != id }) } label: {
                Label(L10n.text("Remove from Watch Now"), systemImage: "rectangle.stack.badge.minus")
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
