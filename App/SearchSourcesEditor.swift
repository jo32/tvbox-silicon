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

    private var scope: SearchSources { store.searchSources }
    private var origin: URL? { store.subscription?.origin }

    /// The sources a search can ask: shown (a hidden source is never searched) and searchable, once each.
    private var groups: [SourceGroup] {
        var seen = Set<Site.ID>()
        return store.sourceGroups(includeHidden: false).compactMap { group in
            // Pinned sources live only in the pinned group: `SourceGroups.make` keeps them out of their
            // subscription's group, so skipping it here hid them from this editor — and a switch of the
            // rule rebuilt the list from these groups alone, silently dropping them from search (#4594).
            // Hidden sources are never searched, so their group stays out.
            guard group.kind != .hidden else { return nil }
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
    /// Two columns, as in Settings: the page and how many sources it asks on the left, the rule and the sources on the
    /// right. Each group has one Select All / Deselect All beside its name and count, and a source's tick leads its row.
    private var tvBody: some View {
        let groups = groups
        let all = groups.flatMap(\.sites)
        return HStack(alignment: .top, spacing: 64) {
            tvSummary(on: all.count(where: included), total: all.count)
                .frame(width: 330, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 64)
                .tvFocusSection()
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(SearchSources.Mode.allCases, id: \.self) { mode in
                            Button { setMode(mode, groups) } label: {
                                TVSettingsRowLabel(title: title(mode), detail: note(mode)) {
                                    if scope.mode == mode { Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold)) }
                                }
                            }
                            .glassRow()
                            .accessibilityAddTraits(scope.mode == mode ? [.isSelected] : [])
                        }
                    }
                    ForEach(groups) { group in tvGroup(group) }
                    SearchWidthTVRows()
                }
                .glassRowInsets()
                .padding(.vertical, 48)
            }
            .tvFocusSection()
        }
        .padding(.leading, 64)
        .padding(.trailing, 24)
        .frame(width: 1240, height: 800)
        .screenBackdrop()
        .onExitCommand { dismiss() }
    }

    private func tvSummary(on: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "checklist").font(.system(size: 60, weight: .medium)).foregroundStyle(.secondary)
            Text(L10n.text("Sources to Search")).font(.system(size: 46, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(L10n.text("Ticked sources are searched. Hidden sources are never searched."))
                .font(.system(size: 24)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(L10n.text("Searching %@ of %@ sources", "\(on)", "\(total)"))
                .font(.system(size: 26, weight: .semibold)).monospacedDigit()
                .padding(.top, 14)
            if scope.isLimited {
                Button(L10n.text("Search Every Source")) { scope.reset() }
                    .font(.system(size: 24, weight: .medium))
                    .glassPill()
                    .padding(.top, 6)
            }
        }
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
            ForEach(group.sites) { site in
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
            }
        }
    }
    #else
    private var pageBody: some View {
        let groups = groups
        let all = groups.flatMap(\.sites)
        let onCount = all.count(where: included)
        let needle = query.trimmingCharacters(in: .whitespaces)
        let shown = needle.isEmpty ? groups : groups.compactMap { group -> SourceGroup? in
            var group = group
            group.sites = group.sites.filter { $0.name.localizedCaseInsensitiveContains(needle) }
            return group.sites.isEmpty ? nil : group
        }
        return VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 10) {
                        ForEach(SearchSources.Mode.allCases, id: \.self) { mode in modeCard(mode, groups) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text(L10n.text("Searching %@ of %@ sources", "\(onCount)", "\(all.count)"))
                                .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                            Spacer(minLength: 8)
                            Button(L10n.text("Select All")) { set(all, true) }
                                .disabled(onCount == all.count)
                                .accessibilityIdentifier("search.sources.all")
                            Button(L10n.text("Deselect All")) { set(all, false) }
                                .disabled(onCount == 0)
                                .accessibilityIdentifier("search.sources.none")
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .appControlSize(.small)
                        filterField
                    }
                    if shown.isEmpty {
                        Text(L10n.text("No Matching Sources")).font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 30)
                    }
                    ForEach(shown) { group in groupSection(group) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { if groups.count == 1 { expanded = Set(groups.map(\.id)) } }
        #if os(iOS)
        .background { Backdrop().ignoresSafeArea() }
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 540, height: 680)
        #endif
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Sources to Search")).font(.title2.weight(.bold))
                Text(L10n.text("Ticked sources are searched. Hidden sources are never searched."))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button { dismiss() } label: { Text(L10n.text("Done")).fontWeight(.semibold).padding(.horizontal, 6) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .appControlSize(.large)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("search.sources.done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    /// One rule, as a card: its name, and what it does with sources added later.
    private func modeCard(_ mode: SearchSources.Mode, _ groups: [SourceGroup]) -> some View {
        let selected = scope.mode == mode
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button { setMode(mode, groups) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(mode)).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(note(mode)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(Color.primary.opacity(selected ? 0.10 : 0.04)))
            .overlay(shape.strokeBorder(Color.primary.opacity(selected ? 0.55 : 0.08), lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("search.sources.mode." + mode.rawValue)
    }

    private var filterField: some View { SourceFilterField(query: $query) }

    private func groupSection(_ group: SourceGroup) -> some View {
        let on = group.sites.count(where: included)
        let allOn = on == group.sites.count
        // A filter shows what it found, folded or not.
        let folded = query.isEmpty && !expanded.contains(group.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.smooth(duration: 0.25)) {
                        if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(folded ? 0 : 90))
                        Text(L10n.text(group.title)).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("\(on)/\(group.sites.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text(group.title))
                Spacer(minLength: 8)
                // One switch for the group: tick them all, or untick them all once they are.
                Button(L10n.text(allOn ? "Deselect All" : "Select All")) { set(group.sites, !allOn) }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            if !folded {
                VStack(spacing: 0) {
                    ForEach(Array(group.sites.enumerated()), id: \.element.id) { index, site in
                        if index > 0 { Divider().padding(.leading, 52) }
                        sourceRow(site)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
        }
    }

    private func sourceRow(_ site: Site) -> some View {
        let searched = included(site)
        let label = SourceLabel(site.name)
        let health = store.health(of: site)
        return Button { set([site], !searched) } label: {
            HStack(spacing: 10) {
                SourceIcon(site: site, label: label, size: 28).opacity(searched ? 1 : 0.4)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(label.parts[0]).font(.callout.weight(.medium)).lineLimit(1)
                            .foregroundStyle(searched ? Color.primary : Color.secondary)
                        // Only trouble is worth a dot here: a list of green ones is noise.
                        if health == .unstable || health == .failing { SourceHealthDot(status: health) }
                    }
                    if label.parts.count > 1 {
                        Text(label.parts.dropFirst().joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: searched ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(searched ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(searched ? "" : L10n.text("Not Searched"))
        .accessibilityAddTraits(searched ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("search.sources.row." + site.key)
    }
    #endif
}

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
