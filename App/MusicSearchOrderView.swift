import SwiftUI
import TVCore

/// The order music sources are asked in (owner 12-16): every source the app can ask, each with its switch (the same
/// switches as Music Settings' and the LX Music Sources page's), dragged into order. On iPhone, iPad and Mac it is the
/// Audio Source sheet in Edit (`MusicSearchOrderSections`); on Apple TV a page of Music Settings, held and moved. The LX
/// Music sources stay together, as they are one source to the player: dragging one reorders them among themselves (their
/// page shows the same order), or moves them all. Nothing is saved until a row moves, so the recommended order follows
/// the subscription until then.
@MainActor @Observable final class MusicSearchOrderModel {
    private(set) var providers: [MusicProviderID] = []
    private(set) var lx: [LXSource] = []
    private(set) var custom = false

    var items: [MusicSearchOrder.Item] {
        MusicSearchOrder.items(providers: providers.filter(Self.listed), lx: lx.map(\.id))
    }

    /// The recommended subscription's channels alone, in their order (the Recommended Channels page).
    var channelItems: [MusicSearchOrder.Item] {
        items.filter { CloudMusic.current?.channel($0.provider) != nil }
    }

    func items(channelsOnly: Bool) -> [MusicSearchOrder.Item] { channelsOnly ? channelItems : items }

    static var footer: String { L10n.text("Sources are tried from the top. Changes apply from the next song.") }
    static var dragFooter: String { L10n.text("Tried from the top. Drag ≡ to change the order.") }

    /// The sources marked music are listed when there are some; the LX block when it has sources (`items`).
    private static func listed(_ provider: MusicProviderID) -> Bool {
        provider == .spider ? !MusicSpiders.shared.all.isEmpty : true
    }
    private static var recommended: [MusicProviderID] { MusicSearchOrder.providers(in: .recommended) }

    func load() {
        providers = MusicSearchOrder.merged(MusicSearchOrder.saved(), recommended: Self.recommended)
        lx = LXSourceLibrary.shared.sources
        custom = MusicSearchOrder.isCustom() && providers != Self.recommended
    }

    func reloadLX() { lx = LXSourceLibrary.shared.sources }

    func move(_ offsets: IndexSet, _ destination: Int, channelsOnly: Bool) {
        guard channelsOnly else { return move(offsets, destination) }
        let moved = MusicSearchOrder.moved(channelItems, from: offsets, to: destination).providers
        let order = MusicSearchOrder.reordered(providers, subset: moved)
        MusicSearchOrder.save(order)
        providers = order
        custom = providers != Self.recommended
    }

    func move(_ offsets: IndexSet, _ destination: Int) {
        let result = MusicSearchOrder.moved(items, from: offsets, to: destination)
        // Sources not listed here (none marked music yet) keep their place.
        let order = MusicSearchOrder.merged(result.providers, recommended: Self.recommended)
        MusicSearchOrder.save(order)
        if !result.lx.isEmpty { LXSourceLibrary.shared.arrange(result.lx) }
        providers = order
        lx = LXSourceLibrary.shared.sources
        custom = providers != Self.recommended
    }

    func reset() {
        MusicSearchOrder.reset()
        load()
    }

    func name(_ item: MusicSearchOrder.Item) -> String {
        switch item {
        case .provider(let provider): provider.name
        case .lx(let id): lx.first { $0.id == id }?.info.name ?? L10n.text("LX Music Source")
        }
    }

    /// The row's quiet line: a channel's catalogs, otherwise what kind of source it is.
    func tags(_ item: MusicSearchOrder.Item) -> [String] {
        if let channel = CloudMusic.current?.channel(item.provider) {
            return MusicPlatform.allCases.filter(channel.platforms.contains).map(\.name)
        }
        return [MusicAudioSources.kind(item.provider)]
    }

    /// A channel that stays silent until the listener enters its key.
    func needsKey(_ item: MusicSearchOrder.Item, music: MusicPlaybackSession) -> Bool {
        guard let channel = CloudMusic.current?.channel(item.provider) else { return false }
        return channel.keyLabel != nil && music.preferences.key(item.provider).isEmpty
    }

    func isOn(_ item: MusicSearchOrder.Item, music: MusicPlaybackSession) -> Binding<Bool> {
        switch item {
        case .provider(let provider):
            return Binding(get: { !music.preferences.disabled.contains(provider) }, set: { on in
                if on { music.preferences.disabled.remove(provider) } else { music.preferences.disabled.insert(provider) }
            })
        case .lx(let id):
            return Binding(get: { [weak self] in self?.lx.first { $0.id == id }?.enabled ?? false }, set: { [weak self] on in
                LXSourceLibrary.shared.setEnabled(id, on)
                self?.reloadLX()
            })
        }
    }
}

#if !os(tvOS)
/// The reorderable list of music sources (owner 12-16), one component for the Recommended Channels page, the Audio
/// Source sheet in Edit and Music Settings › Search Order. Apple's reorderable-list rhythm (Weather's cities, Mail's
/// mailboxes): rows on a fixed 32 pt tile column, a one-line name over one quiet line of grey tags, the switch, then the
/// grab handle. On iPhone and iPad the list is in edit mode, so the handle is the system's own (drag it straight away;
/// the row lifts); on the Mac rows drag as they are and the handle is drawn. A tap on the row opens its page (`open`).
struct MusicOrderSection: View {
    @Environment(Store.self) private var store
    let model: MusicSearchOrderModel
    var channelsOnly = false
    let title: String
    let footer: String
    var open: ((MusicSearchOrder.Item) -> Void)? = nil
    @State private var drops = 0

    var body: some View {
        let music = store.music
        let items = model.items(channelsOnly: channelsOnly)
        Section {
            ForEach(items) { item in
                let index = items.firstIndex(of: item) ?? 0
                MusicOrderRow(name: model.name(item), tags: model.tags(item), needsKey: model.needsKey(item, music: music),
                              isOn: model.isOn(item, music: music), open: open.map { open in { open(item) } })
                    .accessibilityIdentifier("music.searchOrder." + item.id)
                    .contextMenu { MusicSearchOrderMoves(model: model, index: index, count: items.count, channelsOnly: channelsOnly) }
                    .deleteDisabled(true)
                    #if os(iOS)
                    // One-glance rows (~56 pt), as in Apple's own reorderable lists; the list's own insets are roomier.
                    .listRowInsets(EdgeInsets(top: 7, leading: 20, bottom: 7, trailing: 20))
                    #endif
            }
            .onMove { offsets, destination in
                withAnimation(.smooth(duration: 0.3)) { model.move(offsets, destination, channelsOnly: channelsOnly) }
                drops += 1
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: drops)
        if model.custom {
            Section {
                Button(L10n.text("Reset to Recommended Order")) {
                    withAnimation(.smooth(duration: 0.3)) { model.reset() }
                }
                .accessibilityIdentifier("music.searchOrder.reset")
                .id("music.searchOrder.reset")
            }
        }
    }
}

/// One source in `MusicOrderSection`.
struct MusicOrderRow: View {
    let name: String
    let tags: [String]
    var needsKey = false
    let isOn: Binding<Bool>
    var open: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let open {
                Button(action: open) { label }
                    .buttonStyle(.plain)
                    .accessibilityHint(L10n.text("Opens its page."))
            } else {
                label
            }
            Toggle(name, isOn: isOn).labelsHidden().settingsSwitch().fixedSize()
            #if os(macOS)
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            #endif
        }
        .frame(minHeight: 44)
    }

    private var label: some View {
        HStack(spacing: 12) {
            MonogramIcon(seed: name, label: SourceLabel(name), size: 32).saturation(0.78)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                MusicOrderTags(tags: tags, needsKey: needsKey)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .opacity(isOn.wrappedValue ? 1 : 0.5)
        .contentShape(Rectangle())
    }
}

/// The row's quiet line: small grey capsules, on one line (the rest folds into "+2").
struct MusicOrderTags: View {
    let tags: [String]
    var needsKey = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(tags, more: 0)
            if tags.count > 1 { line(Array(tags.prefix(1)), more: tags.count - 1) }
            if needsKey { keyOnly } else { line(Array(tags.prefix(1)), more: 0) }
        }
    }

    /// What matters most when there is room for one tag: that the channel needs its key.
    private var keyOnly: some View { capsule(L10n.text("Needs a key"), symbol: "key.fill") }

    private func line(_ shown: [String], more: Int) -> some View {
        HStack(spacing: 4) {
            if needsKey { capsule(L10n.text("Needs a key"), symbol: "key.fill") }
            ForEach(shown, id: \.self) { capsule($0) }
            if more > 0 { capsule("+\(more)") }
        }
    }

    private func capsule(_ text: String, symbol: String? = nil) -> some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

/// The search order inside the Audio Source sheet in Edit.
struct MusicSearchOrderSections: View {
    @State private var model = MusicSearchOrderModel()

    var body: some View {
        MusicOrderSection(model: model, title: L10n.text("Search Order"), footer: MusicSearchOrderModel.footer)
            .onAppear { model.load() }
            .onReceive(NotificationCenter.default.publisher(for: LXSourceLibrary.changed)) { _ in model.reloadLX() }
    }
}

/// Music Settings › Search Order: the Audio Source list in Edit, pushed (iPhone, iPad) or as its own sheet (Mac).
struct MusicSearchOrderPage: View {
    var body: some View {
        #if os(macOS)
        MusicAudioSourceView(orderOnly: true)
        #else
        MusicAudioSourceView(orderOnly: true)
            .navigationTitle(L10n.text("Search Order"))
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
#endif

/// Move to Top, Up, Down and to Bottom, for a row's context menu (Apple TV's way to move one).
struct MusicSearchOrderMoves: View {
    let model: MusicSearchOrderModel
    let index: Int
    let count: Int
    var channelsOnly = false
    var body: some View {
        if index > 0 {
            Button { move(0) } label: { Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") }
            Button { move(index - 1) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
        }
        if index < count - 1 {
            Button { move(index + 2) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
            Button { move(count) } label: { Label(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") }
        }
    }
    private func move(_ destination: Int) {
        withAnimation(.smooth(duration: 0.3)) { model.move([index], destination, channelsOnly: channelsOnly) }
    }
}

#if os(tvOS)
/// Music Settings › Search Order on Apple TV: press a source to switch it, hold it to move it.
struct MusicSearchOrderView: View {
    @Environment(Store.self) private var store
    @State private var model = MusicSearchOrderModel()

    var body: some View {
        let music = store.music
        SettingsPage(title: L10n.text("Search Order"), symbol: "arrow.up.arrow.down") {
            TVSettingsSection(footer: MusicSearchOrderModel.footer + "\n" + L10n.text("Press and hold a source to move it.")) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    TVSettingsToggle(title: "\(index + 1). " + model.name(item), detail: model.tags(item).joined(separator: " · "), isOn: model.isOn(item, music: music))
                        .contextMenu { MusicSearchOrderMoves(model: model, index: index, count: model.items.count) }
                }
            }
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Reset to Recommended Order")) { model.reset() }.disabled(!model.custom)
            }
        }
        .onAppear { model.load() }
    }
}
#endif

/// Search Order's row in Music Settings.
struct MusicSearchOrderLabel: View {
    var body: some View {
        HStack {
            Label(L10n.text("Search Order"), menuIcon: "arrow.up.arrow.down")
            Spacer()
            #if os(macOS)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("music.searchOrder.open")
    }
}
