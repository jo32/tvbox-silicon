import SwiftUI
import TVCore

/// The play order (owner 12-16): every music source that can be asked for another song's audio, each on its own and
/// movable anywhere among the others: each music server (#8264), each recommended channel, each LX Music source, each
/// source marked music. Each has its switch (the same switches as the channels' page, the LX Music Sources page and
/// Music Settings'). It is Sources › Music › Play Order, the Audio Source sheet in Edit, Music Settings › Play Order, and
/// on Apple TV a page held and moved. Nothing is saved until a row moves, so the recommended order follows the
/// subscription until then. Local Music and music extensions only play their own songs, so they aren't in it.
@MainActor @Observable final class MusicSearchOrderModel {
    private(set) var providers: [MusicProviderID] = []
    private(set) var lx: [LXSource] = []
    private(set) var custom = false

    /// The sources there are now, in order.
    var items: [MusicProviderID] { providers.filter(Self.listed) }

    /// The recommended subscription's channels alone, in their order (the Recommended Channels page).
    var channelItems: [MusicProviderID] { items.filter { CloudMusic.current?.channel($0) != nil } }

    func items(channelsOnly: Bool) -> [MusicProviderID] { channelsOnly ? channelItems : items }

    static var footer: String { L10n.text("Sources are tried from the top. Changes apply from the next song.") }
    static var dragFooter: String { L10n.text("Tried from the top. Drag ≡ to change the order.") }
    static var ownSongsNote: String { L10n.text("Local Music and extensions play only their own songs, so they aren't listed.") }

    private static func listed(_ provider: MusicProviderID) -> Bool {
        if let id = provider.lxSourceID { return LXSourceLibrary.shared.sources.contains { $0.id == id } }
        if let id = provider.spiderID { return MusicSpiders.shared.item(id) != nil }
        if let id = provider.serverID { return MusicServerLibrary.shared.server(id) != nil }
        return provider != .lx && provider != .spider
    }
    private static var recommended: [MusicProviderID] { MusicSearchOrder.providers(in: .recommended) }

    func load() {
        providers = MusicSearchOrder.merged(MusicSearchOrder.saved(), recommended: Self.recommended)
        lx = LXSourceLibrary.shared.sources
        custom = MusicSearchOrder.isCustom() && providers != Self.recommended
    }

    func reloadLX() { lx = LXSourceLibrary.shared.sources }

    func move(_ offsets: IndexSet, _ destination: Int, channelsOnly: Bool = false) {
        let list = items(channelsOnly: channelsOnly)
        let moved = MusicSearchOrder.moved(list, from: offsets, to: destination)
        // The rows shown trade the places they hold; sources not shown keep theirs.
        let order = MusicSearchOrder.reordered(providers, subset: moved)
        MusicSearchOrder.save(order)
        // The LX Music library keeps the same order of its sources (its own page lists them so).
        LXSourceLibrary.shared.arrange(MusicSearchOrder.lxOrder(order))
        providers = order
        lx = LXSourceLibrary.shared.sources
        custom = providers != Self.recommended
    }

    func reset() {
        MusicSearchOrder.reset()
        load()
    }

    func name(_ item: MusicProviderID) -> String { item.name }

    /// The row's quiet line: what kind of source it is (left out on the channels' own page), then its catalogs.
    func tags(_ item: MusicProviderID, kind: Bool = true) -> [String] {
        let catalogs: [MusicPlatform]
        if let channel = CloudMusic.current?.channel(item) {
            catalogs = MusicPlatform.allCases.filter(channel.platforms.contains)
        } else if let id = item.lxSourceID {
            catalogs = lx.first { $0.id == id }?.platforms ?? []
        } else {
            catalogs = []
        }
        return (kind ? [MusicAudioSources.kind(item)] : []) + catalogs.map(\.name)
    }

    /// A channel that stays silent until the listener enters its key.
    func needsKey(_ item: MusicProviderID, music: MusicPlaybackSession) -> Bool {
        guard let channel = CloudMusic.current?.channel(item) else { return false }
        return channel.keyLabel != nil && music.preferences.key(item).isEmpty
    }

    func isOn(_ item: MusicProviderID, music: MusicPlaybackSession) -> Binding<Bool> {
        if let id = item.lxSourceID {
            return Binding(get: { [weak self] in self?.lx.first { $0.id == id }?.enabled ?? false }, set: { [weak self] on in
                LXSourceLibrary.shared.setEnabled(id, on)
                self?.reloadLX()
            })
        }
        return Binding(get: { !music.preferences.disabled.contains(item) }, set: { on in
            if on { music.preferences.disabled.remove(item) } else { music.preferences.disabled.insert(item) }
        })
    }
}

/// "Use Even If Lossy" (owner 12-16), per source: under Lossless First, a complete lossy stream from a marked source
/// plays at its place in the play order, before lossless ones from sources below it. Off for every source by default.
@MainActor enum MusicLossyFirst {
    nonisolated static var title: String { L10n.text("Use Even If Lossy") }
    nonisolated static var footer: String {
        L10n.text("With Lossless First, a complete lossy stream from this source plays before lossless ones from sources below it. Lossless Only still plays only lossless.")
    }
    nonisolated static var skippedReason: String {
        L10n.text("Lossless First: a source with better quality was found. You can set this one to “Use Even If Lossy”.")
    }

    static func binding(_ source: MusicProviderID, music: MusicPlaybackSession) -> Binding<Bool> {
        Binding(get: { music.preferences.lossyFirst.contains(source) }, set: { on in
            if on { music.preferences.lossyFirst.insert(source) } else { music.preferences.lossyFirst.remove(source) }
        })
    }

    /// The item in a source's context menu (Play Order, the Audio Source sheet).
    struct MenuItem: View {
        let source: MusicProviderID
        let music: MusicPlaybackSession
        var body: some View {
            Toggle(isOn: MusicLossyFirst.binding(source, music: music)) { Label(MusicLossyFirst.title, menuIcon: "pin") }
        }
    }

    /// The switch on a source's own page.
    struct SourceGroup: View {
        let source: MusicProviderID
        @Environment(Store.self) private var store
        var body: some View {
            #if os(tvOS)
            TVSettingsSection(footer: MusicLossyFirst.footer) {
                TVSettingsToggle(title: MusicLossyFirst.title, isOn: MusicLossyFirst.binding(source, music: store.music))
            }
            #else
            SettingsGroup(footer: MusicLossyFirst.footer) {
                Toggle(isOn: MusicLossyFirst.binding(source, music: store.music)) {
                    FormLabel(symbol: "pin.fill", tint: .purple, title: MusicLossyFirst.title)
                }
                .settingsSwitch()
                .accessibilityIdentifier("music.source.lossyFirst")
            }
            #endif
        }
    }

    /// The mark after a marked source's name.
    struct Pin: View {
        var body: some View {
            Image(systemName: "pin.fill").font(.caption2.weight(.semibold)).foregroundStyle(.purple)
                .accessibilityLabel(MusicLossyFirst.title)
        }
    }
}

#if !os(tvOS)
/// The reorderable list of music sources (owner 12-16), one component for the Recommended Channels page, the Audio
/// Source sheet in Edit and Sources › Music › Play Order. Apple's reorderable-list rhythm (Weather's cities, Mail's
/// mailboxes): rows on a fixed 32 pt tile column, a one-line name over one quiet line of grey tags, the switch, then the
/// grab handle. On iPhone and iPad the list is in edit mode, so the handle is the system's own (drag it straight away;
/// the row lifts); on the Mac rows drag as they are and the handle is drawn. A tap on the row opens its page (`open`).
struct MusicOrderSection: View {
    @Environment(Store.self) private var store
    let model: MusicSearchOrderModel
    /// The channels' own page: their cards, without the kind tag; the order is Play Order's.
    var channelsOnly = false
    let title: String
    let footer: String?
    var open: ((MusicProviderID) -> Void)? = nil
    @State private var drops = 0
    #if os(macOS)
    @State private var dropTarget: String?
    #endif

    var body: some View {
        let music = store.music
        let items = model.items(channelsOnly: channelsOnly)
        let reorders = !channelsOnly
        Section {
            ForEach(items, id: \.rawValue) { item in
                let index = items.firstIndex(of: item) ?? 0
                MusicOrderRow(name: model.name(item), tags: model.tags(item, kind: !channelsOnly), needsKey: model.needsKey(item, music: music),
                              isOn: model.isOn(item, music: music), pinned: music.preferences.lossyFirst.contains(item), handle: reorders,
                              open: open.map { open in { open(item) } })
                    .accessibilityIdentifier("music.searchOrder." + item.rawValue)
                    .contextMenu {
                        MusicLossyFirst.MenuItem(source: item, music: music)
                        if reorders { MusicSearchOrderMoves(model: model, index: index, count: items.count) }
                    }
                    .deleteDisabled(true)
                    .moveDisabled(!reorders)
                    #if os(macOS)
                    .modifier(MusicOrderDrag(id: item.rawValue, enabled: reorders, target: $dropTarget) { dragged in
                        guard let from = items.firstIndex(where: { $0.rawValue == dragged }), from != index else { return }
                        withAnimation(.smooth(duration: 0.3)) { model.move([from], from < index ? index + 1 : index) }
                        drops += 1
                    })
                    #endif
                    #if os(iOS)
                    // One-glance rows (~56 pt), as in Apple's own reorderable lists; the list's own insets are roomier.
                    .listRowInsets(EdgeInsets(top: 7, leading: 20, bottom: 7, trailing: 20))
                    #endif
            }
            .onMove(perform: reorders ? { offsets, destination in
                withAnimation(.smooth(duration: 0.3)) { model.move(offsets, destination) }
                drops += 1
            } : nil)
        } header: {
            Text(title)
        } footer: {
            if let footer { Text(footer) }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: drops)
        if reorders, model.custom {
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

#if os(macOS)
/// A source dragged onto another takes its place. `onMove` works only in a `List`: in the Mac's settings pages, which
/// are forms, the rows showed a handle and stayed put (#11198).
private struct MusicOrderDrag: ViewModifier {
    private struct Payload: Codable, Transferable {
        let source: String
        static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .json) }
    }
    let id: String
    let enabled: Bool
    @Binding var target: String?
    let move: (String) -> Void
    func body(content: Content) -> some View {
        if enabled {
            content
                .contentShape(Rectangle())
                .draggable(Payload(source: id))
                .dropDestination(for: Payload.self) { items, _ in
                    target = nil
                    guard let dragged = items.first?.source, dragged != id else { return false }
                    move(dragged)
                    return true
                } isTargeted: { over in
                    if over { target = id } else if target == id { target = nil }
                }
                .overlay {
                    if target == id {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                            .padding(.horizontal, -6).allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }
}
#endif

/// One source in `MusicOrderSection`.
struct MusicOrderRow: View {
    let name: String
    let tags: [String]
    var needsKey = false
    let isOn: Binding<Bool>
    /// Marked "Use Even If Lossy": a small pin after the name.
    var pinned = false
    /// Drawn on the Mac; on iPhone and iPad the list's edit mode shows the system's.
    var handle = true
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
            if handle { Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true) }
            #endif
        }
        .frame(minHeight: 44)
    }

    private var label: some View {
        HStack(spacing: 12) {
            MonogramIcon(seed: name, label: SourceLabel(name), size: 32).saturation(0.78)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    if pinned { MusicLossyFirst.Pin() }
                }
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
        MusicOrderSection(model: model, title: L10n.text("Play Order"), footer: MusicSearchOrderModel.footer)
            .onAppear { model.load() }
            .onReceive(NotificationCenter.default.publisher(for: LXSourceLibrary.changed)) { _ in model.reloadLX() }
    }
}

/// Sources › Music › Play Order: every source, dragged into one order.
struct MusicPlayOrderSections: View {
    @State private var model = MusicSearchOrderModel()

    var body: some View {
        MusicOrderSection(model: model, title: L10n.text("Order of Use"),
                          footer: MusicSearchOrderModel.dragFooter + " " + MusicSearchOrderModel.ownSongsNote)
            .onAppear { model.load() }
            .onReceive(NotificationCenter.default.publisher(for: LXSourceLibrary.changed)) { _ in model.reloadLX() }
    }
}

/// The link at the top of a kind's page (Recommended Channels, LX Music Sources): the order lives in Play Order.
struct MusicPlayOrderLink: View {
    var body: some View {
        SettingsGroup {
            RouteLink { MusicSourcesPage(kind: .order) } label: {
                FormLabel(symbol: "arrow.up.arrow.down", tint: .indigo, title: L10n.text("Change the Order of All Sources"))
            }
            .accessibilityIdentifier("music.playOrder.open")
        }
    }
}

/// Music Settings › Play Order: the Audio Source list in Edit, pushed (iPhone, iPad) or as its own sheet (Mac).
struct MusicSearchOrderPage: View {
    var body: some View {
        #if os(macOS)
        MusicAudioSourceView(orderOnly: true)
        #else
        MusicAudioSourceView(orderOnly: true)
            .navigationTitle(L10n.text("Play Order"))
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
        withAnimation(.smooth(duration: 0.3)) { model.move([index], destination) }
    }
}

#if os(tvOS)
/// Play Order on Apple TV (Sources › Music, Music Settings): press a source to switch it, hold it to move it.
struct MusicSearchOrderView: View {
    var body: some View {
        SettingsPage(title: L10n.text("Play Order"), symbol: "arrow.up.arrow.down") { MusicSearchOrderTVSections() }
    }
}

struct MusicSearchOrderTVSections: View {
    @Environment(Store.self) private var store
    @State private var model = MusicSearchOrderModel()

    var body: some View {
        let music = store.music
        TVSettingsSection(footer: MusicSearchOrderModel.footer + "\n" + L10n.text("Press and hold a source to move it.") + "\n" + MusicSearchOrderModel.ownSongsNote) {
            ForEach(Array(model.items.enumerated()), id: \.element.rawValue) { index, item in
                TVSettingsToggle(title: "\(index + 1). " + model.name(item), detail: model.tags(item).joined(separator: " · "), isOn: model.isOn(item, music: music))
                    .contextMenu { MusicSearchOrderMoves(model: model, index: index, count: model.items.count) }
            }
        }
        // Not on an EmptyView, which never appears: the list stayed empty, nothing took the focus, and Back left the app (#8758).
        .onAppear { model.load() }
        if model.custom {
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Reset to Recommended Order")) { model.reset() }
            }
        }
    }
}
#endif

/// Play Order's row in Music Settings.
struct MusicSearchOrderLabel: View {
    var body: some View {
        HStack {
            Label(L10n.text("Play Order"), menuIcon: "arrow.up.arrow.down")
            Spacer()
            #if os(macOS)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("music.searchOrder.open")
    }
}
