import SwiftUI
import TVCore

/// Which sources Global Search asks (#1552), without hiding them from browsing: a tick is a source searched. The rule
/// on top decides what a source the subscription adds later does: searched too (leave out the unticked ones), or not
/// until it is ticked (search only the ticked ones). Each change is saved at once.
struct SearchSourcesEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Groups folded away, by group id, as in the hidden sources editor.
    @State private var collapsed = Set<String>()

    private var scope: SearchSources { store.searchSources }
    private var origin: URL? { store.subscription?.origin }

    /// The sources a search can ask: shown (a hidden source is never searched) and searchable, once each.
    private var groups: [SourceGroup] {
        var seen = Set<Site.ID>()
        return store.sourceGroups(includeHidden: false).compactMap { group in
            // A pinned source is in its own subscription's group too.
            guard group.kind != .pinned, group.kind != .hidden else { return nil }
            var group = group
            group.sites = group.sites.filter { $0.searchable && seen.insert($0.id).inserted }
            return group.sites.isEmpty ? nil : group
        }
    }

    private func included(_ site: Site) -> Bool { origin.map { scope.includes(site, origin: $0) } ?? true }
    private func set(_ sites: [Site], _ on: Bool) {
        guard let origin else { return }
        scope.set(sites, origin: origin, included: on)
    }
    private func setMode(_ mode: SearchSources.Mode, _ groups: [SourceGroup]) {
        guard let origin else { return }
        scope.setMode(mode, sites: groups.flatMap(\.sites), origin: origin)
    }

    private var ruleNote: String {
        L10n.text(scope.mode == .except ? "New sources from your subscriptions are searched too."
                                       : "New sources from your subscriptions aren't searched until you tick them.")
    }

    var body: some View {
        let groups = groups
        #if os(tvOS)
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Ticked sources are searched. Hidden sources are never searched."))
                        .font(.system(size: 24)).foregroundStyle(.secondary).padding(.bottom, 12)
                    ForEach(SearchSources.Mode.allCases, id: \.self) { mode in
                        Button { setMode(mode, groups) } label: {
                            TVSettingsRowLabel(title: title(mode)) {
                                if scope.mode == mode { Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold)) }
                            }
                        }
                        .glassRow()
                        .accessibilityAddTraits(scope.mode == mode ? [.isSelected] : [])
                    }
                    Text(ruleNote).font(.system(size: 22)).foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 8)
                    if scope.isLimited {
                        TVSettingsAction(title: L10n.text("Search Every Source")) { scope.reset() }
                    }
                    ForEach(groups) { group in
                        let on = group.sites.filter(included)
                        Text(L10n.text(group.title)).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                            .padding(.top, 20).padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                        HStack(spacing: 16) {
                            TVSettingsAction(title: L10n.text("Select All")) { set(group.sites, true) }.disabled(on.count == group.sites.count)
                            TVSettingsAction(title: L10n.text("Deselect All")) { set(group.sites, false) }.disabled(on.isEmpty)
                        }
                        .focusSection()
                        ForEach(group.sites) { site in
                            let searched = included(site)
                            let label = SourceLabel(site.name)
                            Button { set([site], !searched) } label: {
                                TVSettingsRowLabel(title: label.parts[0], detail: label.parts.count > 1 ? label.parts.dropFirst().joined(separator: " · ") : nil,
                                                   value: searched ? nil : L10n.text("Not Searched")) {
                                    Image(systemName: searched ? "checkmark.circle.fill" : "circle").font(.system(size: 30))
                                }
                            }
                            .glassRow()
                            .accessibilityAddTraits(searched ? [.isSelected] : [])
                            .accessibilityIdentifier("search.sources.row." + site.key)
                        }
                    }
                }
                .glassRowInsets()
            }
            .screenTitle(L10n.text("Sources to Search"))
            .screenBackdrop()
        }
        .frame(width: 1100, height: 800)
        .onExitCommand { dismiss() }
        #else
        NavigationStack {
            List {
                Section {
                    Picker(selection: Binding(get: { scope.mode }, set: { setMode($0, groups) })) {
                        ForEach(SearchSources.Mode.allCases, id: \.self) { Text(title($0)).tag($0) }
                    } label: { EmptyView() }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("search.sources.mode")
                    #if os(iOS)
                    .listRowBackground(Surface())
                    #endif
                } header: {
                    Text(L10n.text("Ticked sources are searched. Hidden sources are never searched.")).textCase(nil)
                } footer: {
                    Text(ruleNote)
                }
                ForEach(groups) { group in
                    let on = group.sites.filter(included)
                    let folded = collapsed.contains(group.id)
                    Section {
                        if !folded {
                            ForEach(group.sites) { site in
                                let searched = included(site)
                                Button { set([site], !searched) } label: { SearchSourceRow(site: site, searched: searched) }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(searched ? [.isSelected] : [])
                                    .accessibilityIdentifier("search.sources.row." + site.key)
                                    #if os(iOS)
                                    .listRowBackground(Surface())
                                    #endif
                            }
                        }
                    } header: {
                        HStack(spacing: 12) {
                            Button {
                                withAnimation(.smooth) {
                                    if folded { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    Text(L10n.text(group.title)).lineLimit(1)
                                    Text("\(on.count)/\(group.sites.count)").monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityLabel(L10n.text(group.title))
                            Spacer(minLength: 8)
                            Button(L10n.text("Select All")) { set(group.sites, true) }.disabled(on.count == group.sites.count)
                            Button(L10n.text("Deselect All")) { set(group.sites, false) }.disabled(on.isEmpty)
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
            .navigationTitle(L10n.text("Sources to Search"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold)
                        .accessibilityIdentifier("search.sources.done")
                }
                #if os(iOS)
                ToolbarItem(placement: .bottomBar) {
                    Button(L10n.text("Search Every Source")) { scope.reset() }.disabled(!scope.isLimited)
                }
                #else
                ToolbarItem(placement: .destructiveAction) {
                    Button(L10n.text("Search Every Source")) { scope.reset() }.disabled(!scope.isLimited)
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 600)
        #endif
        #endif
    }

    private func title(_ mode: SearchSources.Mode) -> String {
        L10n.text(mode == .except ? "Leave Out Unticked" : "Only Ticked")
    }
}

#if !os(tvOS)
/// One source in `SearchSourcesEditor`: a tick while it is searched, its icon and name, and its health dot.
private struct SearchSourceRow: View {
    @Environment(Store.self) private var store
    let site: Site
    let searched: Bool
    var body: some View {
        let label = SourceLabel(site.name)
        HStack(spacing: 12) {
            Image(systemName: searched ? "checkmark.circle.fill" : "circle").font(.title3)
                .foregroundStyle(searched ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
            SourceIcon(site: site, label: label, size: 32).opacity(searched ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(label.parts[0]).font(.body.weight(.medium)).lineLimit(1)
                        .foregroundStyle(searched ? Color.primary : Color.secondary)
                    SourceHealthDot(status: store.health(of: site))
                }
                if label.parts.count > 1 {
                    Text(label.parts.dropFirst().joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if !searched { Text(L10n.text("Not Searched")).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
#endif
