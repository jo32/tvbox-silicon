import SwiftUI
import TVCore

/// Sources › Music › Recommended Channels (owner 12-16): the music services the recommended subscription lists
/// (`yingxiaMusic`), shown like the other music sources so each can be seen and switched off. One card per channel, in
/// the order sources are asked in (`MusicSearchOrderModel`, the same order as the Audio Source sheet's Edit), with its
/// catalogs and switch. The switches and keys are the ones Music Settings had: `musicDisabledProviders` and the
/// Keychain's channel keys, unchanged.
struct MusicChannelsSection: View {
    @Environment(Store.self) private var store
    @State private var order = MusicSearchOrderModel()
    private let kind = MusicSourceKind.channels

    static var note: String {
        L10n.text("These channels come with the recommended sources subscription. Add it in Sources to play music through them.")
    }

    /// The listing's channels in the order they are asked in; listed channels the routes never ask go last.
    @MainActor static func ordered(_ order: MusicSearchOrderModel) -> [CloudMusic.Channel] {
        let channels = CloudMusic.current?.channels ?? []
        let ranks = order.items.map(\.provider)
        return channels.enumerated().sorted { a, b in
            (ranks.firstIndex(of: a.element.id) ?? ranks.count, a.offset) < (ranks.firstIndex(of: b.element.id) ?? ranks.count, b.offset)
        }.map(\.element)
    }

    private var footer: String? {
        let notes = CloudMusic.current?.notes ?? []
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }

    var body: some View {
        let music = store.music
        let channels = Self.ordered(order)
        Group {
            if channels.isEmpty {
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
                TVSettingsSection(title: L10n.text("Asked in This Order"), footer: footer) {
                    ForEach(channels) { channel in
                        TVSettingsToggle(title: channel.name, detail: channel.detail, isOn: Self.enabled(channel.id, music: music))
                            .contextMenu { moves(channel) }
                    }
                    ForEach(channels.filter { $0.keyLabel != nil }) { channel in
                        TVSettingsField(title: channel.keyLabel ?? channel.name, text: Self.key(channel.id, music: music))
                    }
                }
                #else
                SettingsGroup(title: L10n.text("Asked in This Order"), footer: footer) {
                    ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                        card(channel, order: index + 1, music: music)
                    }
                }
                #endif
            }
        }
        .onAppear { order.load() }
    }

    @ViewBuilder private func moves(_ channel: CloudMusic.Channel) -> some View {
        if let index = order.items.firstIndex(of: .provider(channel.id)) { MusicSearchOrderMoves(model: order, index: index) }
    }

    #if !os(tvOS)
    private func card(_ channel: CloudMusic.Channel, order number: Int, music: MusicPlaybackSession) -> some View {
        let on = Self.enabled(channel.id, music: music)
        return Toggle(isOn: on) {
            Group {
                if channel.keyLabel != nil {
                    RouteLink { MusicChannelDetail(channel: channel) } label: { cardLabel(channel, order: number, music: music) }
                        .buttonStyle(.plain)
                } else {
                    cardLabel(channel, order: number, music: music)
                }
            }
        }
        .settingsSwitch()
        .padding(.vertical, 4)
        .opacity(on.wrappedValue ? 1 : 0.6)
        .contextMenu { moves(channel) }
        .accessibilityIdentifier("music.channel." + channel.id.rawValue)
    }

    private func cardLabel(_ channel: CloudMusic.Channel, order number: Int, music: MusicPlaybackSession) -> some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                MonogramIcon(seed: channel.name, label: SourceLabel(channel.name), size: MusicSourceMetrics.tile)
                Text("\(number)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                    .frame(minWidth: 16, minHeight: 16).background(kind.tint, in: Circle())
                    .offset(x: 4, y: 4)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(channel.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                let byline = Self.byline(channel, music: music)
                if !byline.isEmpty { Text(byline).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                MusicSourceTags(tags: Self.catalogs(channel), tint: kind.tint)
            }
            Spacer(minLength: 4)
        }
        .contentShape(Rectangle())
    }
    #endif

    /// What the listing says about the channel, its credit line, or that it still needs a key.
    static func byline(_ channel: CloudMusic.Channel, music: MusicPlaybackSession) -> String {
        if channel.keyLabel != nil, music.preferences.key(channel.id).isEmpty { return L10n.text("Needs a key") }
        return [channel.detail, channel.credit ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The catalogs the channel plays, in the app's catalog order.
    static func catalogs(_ channel: CloudMusic.Channel) -> [String] {
        MusicPlatform.allCases.filter(channel.platforms.contains).map(\.name)
    }

    static func enabled(_ provider: MusicProviderID, music: MusicPlaybackSession) -> Binding<Bool> {
        Binding(get: { !music.preferences.disabled.contains(provider) }, set: { on in
            if on { music.preferences.disabled.remove(provider) } else { music.preferences.disabled.insert(provider) }
        })
    }

    static func key(_ provider: MusicProviderID, music: MusicPlaybackSession) -> Binding<String> {
        Binding(get: { music.preferences.keys[provider.rawValue] ?? "" }, set: { music.preferences.keys[provider.rawValue] = $0 })
    }
}

#if !os(tvOS)
/// A channel that needs a key: where to enter it, as Music Settings had.
struct MusicChannelDetail: View {
    let channel: CloudMusic.Channel
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        SettingsPage(title: channel.name, symbol: MusicSourceKind.channels.symbol, glassCards: true) {
            SettingsGroup(footer: channel.detail.isEmpty ? nil : channel.detail) {
                Toggle(L10n.text("Use This Channel"), isOn: MusicChannelsSection.enabled(channel.id, music: music)).settingsSwitch()
            }
            SettingsGroup(title: channel.keyLabel ?? L10n.text("Key"), footer: channel.credit) {
                TextField(channel.keyLabel ?? channel.name, text: MusicChannelsSection.key(channel.id, music: music))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .accessibilityIdentifier("music.channel.key")
            }
        }
    }
}
#endif
