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

    static var footer: String { L10n.text("Sources are tried from the top. Changes apply from the next song.") }

    /// The sources marked music are listed when there are some; the LX block when it has sources (`items`).
    private static func listed(_ provider: MusicProviderID) -> Bool {
        provider == .spider ? !MusicSpiders.shared.all.isEmpty : true
    }
    private static var recommended: [MusicProviderID] { MusicSearchOrder.providers(in: .recommended) }

    func load() {
        providers = MusicSearchOrder.merged(MusicSearchOrder.saved(), recommended: Self.recommended)
        lx = LXSourceLibrary.shared.sources
        custom = MusicSearchOrder.isCustom()
    }

    func reloadLX() { lx = LXSourceLibrary.shared.sources }

    func move(_ offsets: IndexSet, _ destination: Int) {
        let result = MusicSearchOrder.moved(items, from: offsets, to: destination)
        // Sources not listed here (none marked music yet) keep their place.
        let order = MusicSearchOrder.merged(result.providers, recommended: Self.recommended)
        MusicSearchOrder.save(order)
        if !result.lx.isEmpty { LXSourceLibrary.shared.arrange(result.lx) }
        providers = order
        lx = LXSourceLibrary.shared.sources
        custom = true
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

    func detail(_ item: MusicSearchOrder.Item, music: MusicPlaybackSession) -> String {
        switch item {
        case .provider(.spider):
            let names = MusicSpiders.shared.all.map(\.name).joined(separator: ", ")
            return MusicAudioSources.kind(.spider) + (names.isEmpty ? "" : " · " + names)
        case .provider(let provider):
            if CloudMusic.current?.channel(provider)?.keyLabel != nil, music.preferences.key(provider).isEmpty {
                return L10n.text("Needs a key in Music Settings")
            }
            return MusicAudioSources.kind(provider)
        case .lx:
            return MusicAudioSources.kind(.lx)
        }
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
/// The search order as list sections, for the Audio Source sheet in Edit: drag handles (always shown on iPhone and iPad
/// while editing; dragged on the Mac), a switch per source, and Reset.
struct MusicSearchOrderSections: View {
    @Environment(Store.self) private var store
    @State private var model = MusicSearchOrderModel()

    var body: some View {
        let music = store.music
        Section {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                let name = model.name(item)
                HStack(spacing: 12) {
                    MonogramIcon(seed: name, label: SourceLabel(name), size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(.body).lineLimit(1)
                        Text(model.detail(item, music: music)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Toggle(name, isOn: model.isOn(item, music: music)).labelsHidden().settingsSwitch()
                }
                .accessibilityIdentifier("music.searchOrder." + item.id)
                .contextMenu { MusicSearchOrderMoves(model: model, index: index) }
            }
            .onMove { offsets, destination in withAnimation(.smooth(duration: 0.25)) { model.move(offsets, destination) } }
        } header: {
            Text(L10n.text("Search Order"))
        } footer: {
            Text(MusicSearchOrderModel.footer)
        }
        Section {
            Button(L10n.text("Reset to Recommended Order")) { withAnimation(.smooth(duration: 0.25)) { model.reset() } }
                .disabled(!model.custom)
                .accessibilityIdentifier("music.searchOrder.reset")
        }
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
    var body: some View {
        let count = model.items.count
        if index > 0 {
            Button { withAnimation(.smooth(duration: 0.25)) { model.move([index], 0) } } label: { Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") }
            Button { withAnimation(.smooth(duration: 0.25)) { model.move([index], index - 1) } } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
        }
        if index < count - 1 {
            Button { withAnimation(.smooth(duration: 0.25)) { model.move([index], index + 2) } } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
            Button { withAnimation(.smooth(duration: 0.25)) { model.move([index], count) } } label: { Label(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") }
        }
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
                    TVSettingsToggle(title: "\(index + 1). " + model.name(item), detail: model.detail(item, music: music), isOn: model.isOn(item, music: music))
                        .contextMenu { MusicSearchOrderMoves(model: model, index: index) }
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
