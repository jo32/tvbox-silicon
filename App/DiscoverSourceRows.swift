import SwiftUI
import TVCore

extension Store {
    /// The sources the viewer put on Discover (#10953), in order. One gone from the subscription or hidden leaves no row.
    func discoverSourceRows(_ config: Subscription) -> [(row: String, site: Site)] {
        let rows = watchNowLayout.discoverRows
        guard !rows.isEmpty else { return [] }
        let sites = WatchNowLayout.sites(for: rows, among: orderedSites(config), origin: config.origin)
        return rows.compactMap { row in sites[WatchNowLayout.parseCustom(row)?.sourceRow ?? row].map { (row: row, site: $0) } }
    }
}

/// The rows of the sources added to Discover, right under Featured Titles: each source's picks, as on Watch Now.
struct DiscoverSourceRows: View {
    @Environment(Store.self) private var store
    var body: some View {
        if let config = store.subscription {
            ForEach(store.discoverSourceRows(config), id: \.row) { item in
                if let custom = WatchNowLayout.parseCustom(item.row) {
                    WatchNowCustomRow(site: item.site, custom: custom, config: config)
                } else {
                    #if os(tvOS)
                    WatchNowTVSourceRail(site: item.site, config: config)
                    #else
                    WatchNowPhoneSourceRail(site: item.site, config: config)
                    #endif
                }
            }
        }
    }
}

/// A source's long-press menu: put its home on Discover as a row, or take it off.
struct DiscoverSourceRowButton: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL
    var body: some View {
        let shown = store.watchNowLayout.showsOnDiscover(site, origin: origin)
        if shown || !store.hiddenSections.contains(.discover) {
            Button { store.watchNowLayout.toggleDiscover(site, origin: origin) } label: {
                Label(L10n.text(shown ? "Remove from Discover" : "Show on Discover"),
                      menuIcon: shown ? "rectangle.stack.badge.minus" : "safari.fill")
            }
            .accessibilityIdentifier("source.discover." + site.key)
        }
    }
}

#if !os(tvOS)
/// Edit Layout's part for those rows: add one, move them, take them off.
struct DiscoverSourceRowsEditor: View {
    @Environment(Store.self) private var store
    @Binding var adding: Bool
    var body: some View {
        if let config = store.subscription {
            let layout = store.watchNowLayout
            let rows = store.discoverSourceRows(config)
            let ids = rows.map(\.row)
            // Rows of sources away for now are kept, after the others.
            let save: ([String]) -> Void = { next in layout.reorderDiscover(next + layout.discoverRows.filter { !ids.contains($0) }) }
            let remove: ((row: String, site: Site)) -> Void = { item in
                if WatchNowLayout.parseCustom(item.row) != nil { layout.toggleDiscoverCustom(item.row) }
                else { layout.toggleDiscover(item.site, origin: config.origin) }
            }
            Section {
                ForEach(rows, id: \.row) { item in
                    HStack {
                        // A category says whose it is: many sources have one named Movies.
                        Text(WatchNowLayout.parseCustom(item.row).map { $0.title + " · " + item.site.name } ?? item.site.name).lineLimit(1)
                        #if os(macOS)
                        Spacer()
                        Button(L10n.text("Remove")) { remove(item) }
                        #endif
                    }
                    .contextMenu {
                        let index = ids.firstIndex(of: item.row) ?? 0
                        Button { save(RowOrder.step(ids, item.row, by: -1)) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
                            .disabled(index == 0)
                        Button { save(RowOrder.step(ids, item.row, by: 1)) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
                            .disabled(index == ids.count - 1)
                        Button(role: .destructive) { remove(item) } label: {
                            Label(L10n.text("Remove"), menuIcon: "trash")
                        }
                    }
                    .accessibilityIdentifier("discover.layout.source." + item.site.key)
                }
                .onMove { save(RowOrder.move(ids, fromOffsets: $0, toOffset: $1)) }
                .onDelete { offsets in save(ids.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)) }
                Button { adding = true } label: {
                    Label(L10n.text("Add a Source's Row"), systemImage: "plus")
                }
                // The list is always being edited on iPhone and iPad, where a plain row button may not take taps.
                .buttonStyle(.borderless)
                .accessibilityIdentifier("discover.layout.addSource")
            } header: {
                Text(L10n.text("Rows from Your Sources"))
            } footer: {
                Text(L10n.text("A source's row shows the picks on its home page. Its name opens the source."))
            }
        }
    }
}

/// The sources to choose a row from.
struct DiscoverSourceRowPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            if let config = store.subscription {
                let layout = store.watchNowLayout
                SitesView(pick: { site in
                    if !layout.showsOnDiscover(site, origin: config.origin) { layout.toggleDiscover(site, origin: config.origin) }
                }, pickable: store.recommendationSites(config).filter { !layout.showsOnDiscover($0, origin: config.origin) },
                   pickTitle: L10n.text("Add a Source's Row"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                    }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 760, minHeight: 520, idealHeight: 680)
        #endif
    }
}
#endif
