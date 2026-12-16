import SwiftUI
import TVCore

/// Sources › Music › Recommended Channels (owner 12-16): the music services the recommended subscription lists
/// (`yingxiaMusic`), shown like the other music sources so each can be seen, switched off and put in order. The list is
/// `MusicOrderSection` (drag the handle; the order is the search order the Audio Source sheet shows); a row opens the
/// channel's page, with its catalogs, key, credit and the subscription's notes about it. The switches and keys are the
/// ones Music Settings had: `musicDisabledProviders` and the Keychain's channel keys, unchanged.
struct MusicChannelsSection: View {
    @Environment(Store.self) private var store
    #if !os(tvOS)
    @Environment(\.openRoute) private var openRoute
    #endif
    @State private var order = MusicSearchOrderModel()
    private let kind = MusicSourceKind.channels

    static var note: String {
        L10n.text("These channels come with the recommended sources subscription. Add it in Sources to play music through them.")
    }

    var body: some View {
        Group {
            if order.channelItems.isEmpty {
                #if os(tvOS)
                TVSettingsSection(footer: Self.note) {
                    TVSettingsAction(title: L10n.text("No Recommended Channels Yet"), value: nil) {}
                }
                #else
                SettingsGroup {
                    MusicSourceEmptyState(icon: kind.icon, symbol: kind.symbol, tint: kind.tint, title: L10n.text("No Recommended Channels Yet"), message: Self.note)
                }
                #endif
            } else {
                #if os(tvOS)
                tvList
                #else
                MusicOrderSection(model: order, channelsOnly: true, title: L10n.text("Order of Use"), footer: MusicSearchOrderModel.dragFooter) { item in
                    guard let channel = CloudMusic.current?.channel(item.provider) else { return }
                    openRoute?(Route { AnyView(MusicChannelDetail(channel: channel)) })
                }
                #endif
            }
        }
        .onAppear { order.load() }
        #if DEBUG && !os(tvOS)
        // `-qaOpenChannel <n>`: opens the n-th channel's page (1 = the first) once the list is there.
        .task {
            let n = UserDefaults.standard.integer(forKey: "qaOpenChannel")
            guard n > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            order.load()
            let items = order.channelItems
            guard items.indices.contains(n - 1), let channel = CloudMusic.current?.channel(items[n - 1].provider) else { return }
            openRoute?(Route { AnyView(MusicChannelDetail(channel: channel)) })
        }
        #endif
    }

    #if os(tvOS)
    /// Apple TV: press to switch, hold to move; keys below.
    @ViewBuilder private var tvList: some View {
        let music = store.music
        let items = order.channelItems
        TVSettingsSection(title: L10n.text("Order of Use"), footer: L10n.text("Press and hold a source to move it.")) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                TVSettingsToggle(title: order.name(item), detail: order.tags(item).joined(separator: " · "), isOn: order.isOn(item, music: music))
                    .contextMenu { MusicSearchOrderMoves(model: order, index: index, count: items.count, channelsOnly: true) }
            }
        }
        let keyed = (CloudMusic.current?.channels ?? []).filter { $0.keyLabel != nil }
        if !keyed.isEmpty {
            TVSettingsSection(title: L10n.text("Key")) {
                ForEach(keyed) { channel in
                    TVSettingsField(title: channel.keyLabel ?? channel.name, text: Self.key(channel.id, music: music))
                }
            }
        }
        if order.custom {
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Reset to Recommended Order")) { order.reset() }
            }
        }
    }
    #endif

    static func enabled(_ provider: MusicProviderID, music: MusicPlaybackSession) -> Binding<Bool> {
        Binding(get: { !music.preferences.disabled.contains(provider) }, set: { on in
            if on { music.preferences.disabled.remove(provider) } else { music.preferences.disabled.insert(provider) }
        })
    }

    static func key(_ provider: MusicProviderID, music: MusicPlaybackSession) -> Binding<String> {
        Binding(get: { music.preferences.keys[provider.rawValue] ?? "" }, set: { music.preferences.keys[provider.rawValue] = $0 })
    }

    /// The subscription's notes that are about this channel (they name it).
    static func notes(_ channel: CloudMusic.Channel) -> [String] {
        (CloudMusic.current?.notes ?? []).filter { $0.localizedCaseInsensitiveContains(channel.name) }
    }
}

#if !os(tvOS)
/// A channel's page: what it is, the catalogs it plays from, its switch, its key, and what its makers ask (credit, limits).
struct MusicChannelDetail: View {
    let channel: CloudMusic.Channel
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        let kind = MusicSourceKind.channels
        SettingsPage(title: channel.name, symbol: kind.symbol, glassCards: true) {
            SettingsGroup {
                MusicSourceHeader(name: channel.name, byline: kind.title, summary: channel.detail)
            }
            SettingsGroup(title: L10n.text("Catalogs")) {
                ForEach(MusicPlatform.allCases.filter(channel.platforms.contains), id: \.self) { platform in
                    FormLabel(symbol: "music.note.list", tint: kind.tint, title: platform.name)
                }
            }
            SettingsGroup {
                Toggle(isOn: MusicChannelsSection.enabled(channel.id, music: music)) {
                    FormLabel(symbol: "power", tint: .green, title: L10n.text("Use This Channel"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("music.channel.enabled")
            }
            if let label = channel.keyLabel {
                SettingsGroup(title: L10n.text("Key"), footer: music.preferences.key(channel.id).isEmpty ? L10n.text("Stays off until a key is entered.") : nil) {
                    TextField(label, text: MusicChannelsSection.key(channel.id, music: music))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .accessibilityIdentifier("music.channel.key")
                }
            }
            let about = Self.about(channel)
            if !about.isEmpty {
                SettingsGroup(title: L10n.text("About")) {
                    ForEach(about, id: \.self) { line in
                        Text(line).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    /// Credit, the request limit and the subscription's notes about it.
    static func about(_ channel: CloudMusic.Channel) -> [String] {
        var lines: [String] = []
        if let credit = channel.credit, !credit.isEmpty { lines.append(credit) }
        if let budget = channel.budget { lines.append(L10n.text("Up to %lld requests every 5 minutes.", budget)) }
        return lines + MusicChannelsSection.notes(channel)
    }
}
#endif
