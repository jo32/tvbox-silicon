import SwiftUI
import TVCore

/// Apple TV's Music source row: the name opens its page, the switch opens source selection, and Refresh asks it again
/// (#10720, as Watch Now's in #9918 and the comics page's in #9914). Other platforms use MusicHomeSourceCapsules.
struct MusicHomeSourceBar: View {
    let source: MusicHomeSource
    let model: MusicBrowseModel
    /// Off over an added source's lists (#7816): the switch is the chosen source's.
    var switches = true

    var body: some View {
        #if os(tvOS)
        HStack(spacing: 24) {
            RouteLink { MusicSourcePage(source: source) } label: {
                Label(source.name, systemImage: "chevron.right").lineLimit(1)
            }
            .glassPill()
            .accessibilityIdentifier("music.home.open")
            RouteLink { MusicHomeSourcePicker() } label: { Image(systemName: "arrow.left.arrow.right") }
                .glassPill()
                .accessibilityLabel(L10n.text("Switch Music Source"))
                .accessibilityIdentifier("music.home.switch")
            Spacer(minLength: 0)
            Button { Task { await model.load(refresh: true) } } label: { Image(systemName: "arrow.clockwise") }
                .glassPill()
                .disabled(model.loading)
                .accessibilityLabel(L10n.text("Refresh"))
        }
        .focusSection()
        #else
        HStack(spacing: 8) {
            // The name switches and Details opens the page, as Watch Now's source bar does (#10720): the name used
            // to open the page and switching sat beside it as a bare icon, so the first button did not do what its
            // name promised. An added source's bar (`switches` off) has nothing to switch to, so its name still
            // opens its page and no Details repeats it.
            RouteLink { if switches { MusicHomeSourcePicker() } else { MusicSourcePage(source: source) } } label: {
                HStack(spacing: 6) {
                    Text(source.name).lineLimit(1)
                    Image(systemName: switches ? "chevron.up.chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel(switches ? L10n.text("Switch Music Source") : source.name)
            .accessibilityValue(switches ? source.name : "")
            .accessibilityIdentifier(switches ? "music.home.switch" : "music.home.open")
            #if os(macOS)
            .help(switches ? L10n.text("Switch Music Source") : source.name)
            #endif
            if switches {
                RouteLink { MusicSourcePage(source: source) } label: {
                    HStack(spacing: 6) {
                        Text(L10n.text("Details")).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityIdentifier("music.home.open")
            }
            Spacer(minLength: 8)
            Button { Task { await model.load(refresh: true) } } label: {
                ZStack {
                    if model.loading {
                        ProgressView().appControlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.loading)
            .accessibilityLabel(L10n.text(model.loading ? "Loading…" : "Refresh"))
            #if os(macOS)
            .help(L10n.text("Refresh"))
            #endif
        }
        #endif
    }
}

private func musicHomeExtraIDs(choosing next: MusicHomeSource, from current: MusicHomeSource, saved: String) -> String {
    var extras = MusicHomeSource.extras(saved, besides: current)
    guard next != current else { return extras.map(\.id).joined(separator: "\n") }

    // Replace a selected extra in place; otherwise preserve extra order and evict the last at the cap.
    let position = extras.firstIndex(of: next) ?? extras.endIndex
    extras.removeAll { $0 == next }
    if extras.count >= MusicHomeSource.extraLimit { extras.removeLast() }
    extras.insert(current, at: min(position, extras.count))
    return extras.map(\.id).joined(separator: "\n")
}

#if !os(tvOS)
/// The chosen source and the extra sources, sharing one row with the source picker and refresh controls.
struct MusicHomeSourceCapsules: View {
    @Environment(\.openRoute) private var openRoute
    @Binding var chosenID: String
    @Binding var extraIDs: String
    let source: MusicHomeSource
    let model: MusicBrowseModel

    var body: some View {
        let sources = [source] + MusicHomeSource.extras(extraIDs, besides: source)
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sources) { item in capsule(item, selected: item == source) }
                }
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("music.home.shelfSources")
            RouteLink { MusicHomeSourcePicker() } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Switch Music Source"))
            .accessibilityIdentifier("music.home.switch")
            #if os(macOS)
            .help(L10n.text("Switch Music Source"))
            #endif
            Button { Task { await model.load(refresh: true) } } label: {
                ZStack {
                    if model.loading {
                        ProgressView().appControlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.loading)
            .accessibilityLabel(L10n.text(model.loading ? "Loading…" : "Refresh"))
            .accessibilityIdentifier("music.home.refresh")
            #if os(macOS)
            .help(L10n.text("Refresh"))
            #endif
        }
    }

    private func capsule(_ source: MusicHomeSource, selected: Bool) -> some View {
        Button {} label: {
            Text(source.name)
                .font(.subheadline.weight(selected ? .bold : .regular))
                .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.62))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: SourceStrip.controlSize)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(selected ? 0.16 : 0.06), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.5)
                .exclusively(before: TapGesture())
                .onEnded { gesture in
                    switch gesture {
                    case .first(true):
                        openRoute?(Route { AnyView(MusicSourcePage(source: source)) })
                    case .first(false):
                        break
                    case .second(_):
                        choose(source)
                    }
                }
        )
        .accessibilityAction(.default) { choose(source) }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("music.home.source." + source.id)
        #if os(macOS)
        .help(source.name)
        #endif
    }

    private func choose(_ source: MusicHomeSource) {
        guard source != self.source else { return }
        extraIDs = musicHomeExtraIDs(choosing: source, from: self.source, saved: extraIDs)
        chosenID = source.id
    }
}
#endif

/// Every source the Music page can show, to choose one: the catalogs, the sources marked music, the music extensions with
/// lists. Choosing goes back to the page, which shows that source.
struct MusicHomeSourcePicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    private var openSection = SectionOpener()
    @StoredSetting(MusicHomeSource.key) private var chosenID = MusicHomeSource.standard.id
    #if !os(tvOS)
    @StoredSetting(MusicHomeSource.extraKey) private var extraIDs = ""
    #endif

    var body: some View {
        // Sources marked or extensions added meanwhile show at once.
        let _ = store.musicHomes.revision
        let chosen = MusicHomeSource.chosen(chosenID)
        let all = MusicHomeSource.available
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                group(L10n.text("Catalogs"), all.filter { $0.platform != .spider && $0.platform != .ext }, chosen: chosen)
                group(L10n.text("Spider Sources"), all.filter { $0.platform == .spider }, chosen: chosen)
                group(L10n.text("Music Extensions"), all.filter { $0.platform == .ext }, chosen: chosen)
                VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                    Button(action: manage) {
                        row(L10n.text("Manage Music Sources"), icon: "k-sliders-indigo", detail: nil, checked: false, chevron: true)
                    }
                    .glassRow()
                    .accessibilityIdentifier("music.home.manage")
                    Text(L10n.text("The Music page shows the chosen source's charts and playlists. Search still looks in all your music sources."))
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, 4).padding(.top, 6)
                    #if !os(tvOS)
                    if all.count > 1 {
                        Text(L10n.text("Tap the plus beside another source to add it to the Music page's capsule row, up to %lld.", MusicHomeSource.extraLimit))
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                    #endif
                }
                .tvFocusSection()
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(L10n.text("Music Source"))
        .musicPlayerInset()
    }

    @ViewBuilder private func group(_ title: String, _ sources: [MusicHomeSource], chosen: MusicHomeSource) -> some View {
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                SectionHeader(title: title).padding(.bottom, 6)
                ForEach(sources) { source in
                    let choose = Button {
                        #if !os(tvOS)
                        extraIDs = musicHomeExtraIDs(choosing: source, from: chosen, saved: extraIDs)
                        #endif
                        chosenID = source.id
                        dismiss()
                    } label: {
                        row(source.name, icon: Self.icon(source), detail: Self.detail(source), checked: source == chosen, chevron: false)
                    }
                    .glassRow()
                    .accessibilityIdentifier("music.home.source." + source.id)
                    #if os(tvOS)
                    choose
                    #else
                    HStack(spacing: 4) {
                        choose
                        if source != chosen { extraButton(source, chosen: chosen) }
                    }
                    #endif
                }
            }
            .tvFocusSection()
        }
    }

    #if !os(tvOS)
    /// Adds the source to the Music page's capsule row, or takes it out (#7816).
    private func extraButton(_ source: MusicHomeSource, chosen: MusicHomeSource) -> some View {
        let extras = MusicHomeSource.extras(extraIDs, besides: chosen), added = extras.contains(source)
        return Button {
            withAnimation(ContinuousMotion.rows) { extraIDs = MusicHomeSource.togglingExtra(source, in: extraIDs, besides: chosen) }
        } label: {
            Image(systemName: added ? "checkmark.circle.fill" : "plus.circle").font(.title3)
                .foregroundStyle(added ? Brand.accent : Color.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!added && extras.count >= MusicHomeSource.extraLimit)
        .accessibilityLabel(L10n.text("Also Show on the Music Page") + " · " + source.name)
        .accessibilityAddTraits(added ? .isSelected : [])
        .accessibilityIdentifier("music.home.extra." + source.id)
        #if os(macOS)
        .help(L10n.text("Also Show on the Music Page"))
        #endif
    }
    #endif

    private func row(_ name: String, icon: String, detail: String?, checked: Bool, chevron: Bool) -> some View {
        HStack(spacing: MusicLayout.gap) {
            GlyphTile(symbol: icon, tint: .primary, size: Self.iconSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if checked {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
                    .accessibilityLabel(L10n.text("Selected"))
            } else if chevron {
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Sources › Music, where sources are marked music and extensions added. Opened as a heading opens a
    /// section (`SectionOpener`): with Music and Sources both in More, setting `store.section` pushed Sources
    /// onto More's stack but left the section set to `.sites` after Back popped it, so tapping Manage again
    /// assigned the same value, nothing observed a change, and the row did nothing (#7612). Pushing onto this
    /// page's own stack works every time, and Back returns here.
    /// The opener has to reach this page for that: the phone's pushed pages are given the stack's `openRoute`,
    /// as the Mac's and Apple TV's are. Without it `SectionOpener` had no opener to push with and fell back to
    /// the switch that failed above, so the row did nothing on the phone (#7710).
    private func manage() {
        store.sourcesAnchor = "music"
        openSection(.sites)
    }

    #if os(tvOS)
    private static let iconSize: CGFloat = 44
    #else
    private static let iconSize: CGFloat = 34
    #endif

    /// The kind's artwork on Sources › Music.
    static func icon(_ source: MusicHomeSource) -> String {
        switch source {
        case .catalog: "k-audio-lines-pink"
        case .spider: "k-playlist-indigo"
        case .ext: "k-package-purple"
        }
    }

    static func detail(_ source: MusicHomeSource) -> String? {
        switch source {
        case .catalog: L10n.text("Charts, playlists and new albums")
        case .spider, .ext: nil
        }
    }
}

/// One music source's own page: its charts and playlists in the Music page's design, and a search of its songs, as a video
/// source's page has its categories and search. A source marked music opens here from Sources too, not on the video page.
struct MusicSourcePage: View {
    @Environment(Store.self) private var store
    let source: MusicHomeSource
    @State private var query = ""
    /// The query the results are for; empty shows the source's lists.
    @State private var searched = ""
    @State private var results: [MusicTrack] = []
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        let _ = store.musicHomes.revision
        let model = store.musicHomes.model(source)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty, typed != searched {
                    SearchQueryButton(query: typed) { Task { await search(typed) } }.padding(.bottom, 12)
                }
                #endif
                if searched.isEmpty && !busy {
                    lists(model)
                } else {
                    songs
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .browseSearchable(text: $query, prompt: L10n.text("Search Songs"))
        .onSearchSubmit { Task { await search(query) } }
        #if !os(tvOS)
        // As on the Music page: results follow the typing, a moment after it stops.
        .task(id: query) {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { clear(); return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, text != searched else { return }
            await search(text)
        }
        #else
        .onChange(of: query) { _, text in if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { clear() } }
        #endif
        .task(id: "\(source.id)|\(store.musicHomes.revision)") { await model.load() }
        #if os(iOS)
        .refreshable { await model.load(refresh: true) }
        #endif
        .screenTitle(source.name)
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }

    @ViewBuilder private func lists(_ model: MusicBrowseModel) -> some View {
        if !model.sections.isEmpty {
            MusicBrowseShelves(sections: model.sections).padding(.bottom, 28)
        } else if model.loading || !model.loaded {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
        } else {
            EmptyResults(symbol: "music.note.list", title: L10n.text("No Lists"),
                         message: L10n.text("This source has no charts or playlists to show. Search it for songs, or try again."),
                         action: L10n.text("Try Again"), actionSymbol: "arrow.clockwise") { Task { await model.load(refresh: true) } }
        }
    }

    @ViewBuilder private var songs: some View {
        if busy && results.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
        } else if let failure, results.isEmpty {
            ErrorState(title: L10n.text("Unable to Search Music"), message: failure, details: "",
                       retry: { Task { await search(searched) } }, busy: busy)
                .padding(.vertical, 24).tvFocusSection()
        } else if results.isEmpty {
            EmptyResults(symbol: "music.note", title: L10n.text("No Matching Songs"), message: L10n.text("Try the song's full name, or add the artist."))
        } else {
            ForEach(results) { track in
                MusicTrackRow(track: track) { play(from: track) }
            }
        }
    }

    private func clear() {
        searched = ""; results = []; failure = nil; busy = false
    }

    private func search(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { clear(); return }
        searched = text; busy = true; failure = nil
        do {
            let found = try await MusicHomeFeed(source).search(text)
            guard searched == text else { return }
            results = found
        } catch {
            guard searched == text, !Task.isCancelled else { return }
            results = []; failure = error.localizedDescription
        }
        if searched == text { busy = false }
    }

    /// A song plays with the results after it queued, as on the Music page.
    private func play(from track: MusicTrack) {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        guard let index = results.firstIndex(of: track) else { store.music.play(track); return }
        store.music.play(MusicQueue(tracks: results, start: index))
    }
}

#if !os(tvOS)
extension MusicHomeSection {
    var title: String {
        switch self {
        case .library: L10n.text("My Library")
        case .popular: L10n.text("Popular on Yingxia")
        case .videos: L10n.text("Latest Music Videos")
        case .source: L10n.text("Charts, playlists and new albums")
        case .recent: L10n.text("Recently Played")
        }
    }
}

/// Music Settings › Edit Layout (#9128): the Music page's sections, each with its switch, in order. A section moves by
/// dragging or from its menu, as Discover's shelves do.
struct MusicHomeLayoutEditor: View {
    @Environment(Store.self) private var store
    @StoredSetting(MusicHomeSource.key) private var chosenID = MusicHomeSource.standard.id
    @StoredSetting(MusicHomeSection.orderKey) private var order = ""
    @StoredSetting(MusicHomeSection.hiddenKey) private var hidden = ""
    @StoredSetting(MusicBrowse.hiddenShelvesKey) private var hiddenShelves = ""
    @StoredSetting(MusicBrowse.shelfOrderKey) private var shelfOrder = ""
    @StoredSetting(MusicBrowse.shelfStyleKey) private var shelfStyle = MusicBrowse.ShelfStyle.standard

    var body: some View {
        let _ = store.musicHomes.revision
        let source = MusicHomeSource.chosen(chosenID)
        let model = store.musicHomes.model(source)
        let sections = MusicHomeSection.ordered(order), ids = sections.map(\.rawValue)
        let save: ([String]) -> Void = { order = $0.joined(separator: ",") }
        let shelves = MusicBrowse.ordered(MusicBrowse.shown(model.sections, hidden: hiddenShelves), saved: shelfOrder)
        let shelfIDs = shelves.map(\.id)
        let previousShelfOrder = shelfOrder.isEmpty
            ? MusicBrowse.storingShelfOrder(model.sections.map(\.id), preserving: "")
            : shelfOrder
        List {
            Section {
                Picker(L10n.text("Shelf Display"), selection: $shelfStyle) {
                    Text(L10n.text("Thumbnails")).tag(MusicBrowse.ShelfStyle.thumbnails)
                    Text(L10n.text("List")).tag(MusicBrowse.ShelfStyle.list)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("music.layout.shelfStyle")
            } header: {
                Text(L10n.text("Shelf Display"))
            }
            Section {
                ForEach(sections) { section in
                    Toggle(section.title, isOn: Binding(get: { !MusicHomeSection.hidden(hidden).contains(section) },
                                                        set: { hidden = MusicHomeSection.setting(section, shown: $0, in: hidden) }))
                        .settingsSwitch()
                        .disabled(!section.canHide)
                        .accessibilityIdentifier("music.layout." + section.rawValue)
                        .contextMenu {
                            Button { save(RowOrder.step(ids, section.rawValue, by: -1)) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
                                .disabled(section == sections.first)
                            Button { save(RowOrder.step(ids, section.rawValue, by: 1)) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
                                .disabled(section == sections.last)
                        }
                }
                .onMove { save(RowOrder.move(ids, fromOffsets: $0, toOffset: $1)) }
            } footer: {
                Text(L10n.text("Drag a shelf to move it."))
            }
            if !shelves.isEmpty {
                Section {
                    ForEach(shelves) { shelf in
                        Text(shelf.title).lineLimit(1)
                            .contextMenu {
                                Button { shelfOrder = MusicBrowse.storingShelfOrder(RowOrder.step(shelfIDs, shelf.id, by: -1), preserving: previousShelfOrder) } label: {
                                    Label(L10n.text("Move Up"), menuIcon: "arrow.up")
                                }
                                .disabled(shelf == shelves.first)
                                Button { shelfOrder = MusicBrowse.storingShelfOrder(RowOrder.step(shelfIDs, shelf.id, by: 1), preserving: previousShelfOrder) } label: {
                                    Label(L10n.text("Move Down"), menuIcon: "arrow.down")
                                }
                                .disabled(shelf == shelves.last)
                            }
                    }
                    .onMove {
                        shelfOrder = MusicBrowse.storingShelfOrder(RowOrder.move(shelfIDs, fromOffsets: $0, toOffset: $1), preserving: previousShelfOrder)
                    }
                } header: {
                    Text(L10n.text("Music Shelves"))
                } footer: {
                    Text(L10n.text("Drag a shelf to move it."))
                }
            }
            // Shelves hidden from their heading's menu (#6866), each with its way back.
            let away = MusicBrowse.hiddenShelves(hiddenShelves)
            if !away.isEmpty {
                Section(L10n.text("Hidden")) {
                    ForEach(away) { shelf in
                        HStack {
                            Text(shelf.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Button(L10n.text("Show")) {
                                withAnimation(ContinuousMotion.rows) { hiddenShelves = MusicBrowse.showingShelf(shelf.id, in: hiddenShelves) }
                            }
                            .accessibilityIdentifier("music.layout.show." + shelf.id)
                        }
                    }
                }
            }
            Section {
                Button(L10n.text("Restore Defaults")) {
                    order = ""; hidden = ""; hiddenShelves = ""; shelfOrder = ""; shelfStyle = .standard
                }
                    .disabled(order.isEmpty && hidden.isEmpty && hiddenShelves.isEmpty && shelfOrder.isEmpty && shelfStyle == .standard)
                    .accessibilityIdentifier("music.layout.reset")
            }
        }
        .task(id: "\(source.id)|\(store.musicHomes.revision)") { await model.load() }
        #if os(iOS)
        // The drag handles from the start: this page is only for arranging.
        .environment(\.editMode, .constant(.active))
        .navigationTitle(L10n.text("Edit Layout"))
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
#endif
