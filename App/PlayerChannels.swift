#if !os(tvOS)
import SwiftUI
import TVCore

/// The player's channel list (#1010): the list the live channel was picked from, to switch channels without leaving the
/// player, and the channel's lines (#679) when it has several. `label` is the button's face in its row's style.
struct PlayerChannelsButton<Label: View>: View {
    let channel: Channel
    let session: PlaybackSession
    @Binding var isPresented: Bool
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    var body: some View {
        if PlayerChannelsSheet.offered(for: channel, session: session, in: store) {
            Button(action: { isPresented = true }, label: label)
                .help(L10n.text("Channel List"))
                .accessibilityLabel(L10n.text("Channel List"))
                .accessibilityIdentifier("player.channels")
        }
    }
}

extension View {
    /// The channel list, on a view that stays while the player's controls come and go, as the episodes sheet is.
    func playerChannelsSheet(isPresented: Binding<Bool>, channel: Channel, session: PlaybackSession) -> some View {
        modifier(PlayerSheetPresentation(isPresented: isPresented) { PlayerChannelsSheet(channel: channel, session: session).playerSheet() })
    }

    /// The channel list as a see-through panel beside the picture (#3817), on the player's whole screen: a sheet hid
    /// the channel playing (all of it on a phone held sideways), so each channel picked had to be closed to be seen.
    /// The panel stays open as channels are picked; a tap beside it closes it.
    func playerChannelsPanel(isPresented: Binding<Bool>, channel: Channel, session: PlaybackSession) -> some View {
        modifier(PlayerChannelsPanelPresentation(isPresented: isPresented, channel: channel, session: session))
    }
}

private struct PlayerChannelsPanelPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let channel: Channel
    let session: PlaybackSession

    func body(content: Content) -> some View {
        content.overlay {
            if isPresented {
                PlayerChannelsPanel(channel: channel, session: session) { isPresented = false }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isPresented)
    }
}

/// Where the panel goes in a player of `size`: down the trailing side when the player is wide (a phone or an iPad held
/// sideways, a Mac window), else under a 16:9 picture centred in a tall one, leaving the picture uncovered (an iPad
/// held upright too: beside the picture, the panel covered a third of it).
enum PlayerChannelsPanelLayout: Equatable {
    case side(width: CGFloat)
    case bottom(height: CGFloat)

    init(size: CGSize) {
        if size.width >= size.height {
            self = .side(width: min(400, max(300, (size.width * 0.4).rounded())))
        } else {
            // Below the picture, which sits in the middle: half of what it leaves, with room for four rows at least.
            let below = (size.height - size.width * 9 / 16) / 2
            self = .bottom(height: min(size.height * 0.6, max(300, below.rounded())))
        }
    }
}

/// The panel: the list's title and Close at the top, the channels under them on a dark see-through backing.
private struct PlayerChannelsPanel: View {
    let channel: Channel
    let session: PlaybackSession
    let close: () -> Void
    @Environment(Store.self) private var store

    var body: some View {
        GeometryReader { geometry in
            let layout = PlayerChannelsPanelLayout(size: geometry.size)
            ZStack(alignment: layout.alignment) {
                // Beside the panel the picture shows as it is, and a tap there closes the panel.
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: close).ignoresSafeArea()
                    .accessibilityHidden(true)
                panel
                    .frame(width: layout.width, height: layout.height)
            }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
    }

    private var panel: some View {
        let playing = store.playing ?? channel
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(store.lineup(for: playing)?.title ?? playing.name).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Close"))
                .accessibilityIdentifier("player.channels.close")
            }
            .padding(.horizontal, 16).padding(.top, 14)
            #if os(macOS)
            // Under the window's buttons and title bar, which the player draws over.
            .padding(.top, 18)
            #endif
            PlayerChannelsList(channel: channel, session: session)
        }
        .foregroundStyle(.white)
        .background {
            Rectangle().fill(.ultraThinMaterial).overlay { Rectangle().fill(.black.opacity(0.45)) }
                .ignoresSafeArea()
        }
        .accessibilityIdentifier("player.channels.panel")
    }
}

private extension PlayerChannelsPanelLayout {
    var alignment: Alignment { if case .side = self { .trailing } else { .bottom } }
    var width: CGFloat? { if case .side(let width) = self { width } else { nil } }
    var height: CGFloat? { if case .bottom(let height) = self { height } else { nil } }
}

/// The channels a group at a time, the playing one marked and scrolled to, with the lines above them. In a sheet,
/// half the screen on a phone; the Mac's own player shows it as a panel beside the picture (`playerChannelsPanel`).
struct PlayerChannelsSheet: View {
    let channel: Channel
    let session: PlaybackSession
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The viewer chose a channel here: the sheet closes once it plays.
    @State private var picked = false

    static let symbol = "list.bullet.rectangle"

    /// A channel picked from a list of several, or one of several lines.
    @MainActor static func offered(for channel: Channel, session: PlaybackSession, in store: Store) -> Bool {
        store.lineup(for: channel) != nil || session.lines.count > 1 || store.replayLineup(for: channel) != nil
    }

    /// The channel playing now.
    private var playing: Channel { store.playing ?? channel }

    var body: some View {
        NavigationStack {
            PlayerChannelsList(channel: channel, session: session) { picked = true }
                .navigationTitle(store.lineup(for: playing)?.title ?? playing.name)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
                }
        }
        .environment(\.glassControls, true)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 560)
        #endif
        .onChange(of: store.playing) { _, _ in if picked { dismiss() } }
    }
}

/// The lines, the replay buttons and the groups above the channels, for the sheet and the panel. `picked` hears of a
/// channel or line chosen here.
struct PlayerChannelsList: View {
    let channel: Channel
    let session: PlaybackSession
    var picked: () -> Void = {}
    @Environment(Store.self) private var store
    @State private var group: String?

    /// The channel playing now.
    private var playing: Channel { store.playing ?? channel }

    var body: some View {
        content.environment(store.guide(for: playing))
    }

    private var content: some View {
        let playing = playing
        let channels = store.lineup(for: playing)?.channels ?? []
        var seen = Set<String>()
        let groups = channels.map(\.group).filter { seen.insert($0).inserted }
        let shown = group.flatMap { groups.contains($0) ? $0 : nil } ?? playing.group
        let items = groups.count > 1 ? channels.filter { $0.group == shown } : channels
        // The lines and groups stay put above the channels: in the same scroll view, choosing a group scrolled them away.
        return VStack(spacing: 0) {
            if let live = store.liveChannel(for: playing), store.guide(for: playing) != nil, ProgramCatchup.supports(live) || playing.replay != nil {
                HStack {
                    ProgrammeCatchupButton(channel: live, line: playing.replay == nil ? session.line : 0) {
                        picked(); store.playing = $0
                    }
                    if playing.replay != nil {
                        Button(L10n.text("Back to Live")) { picked(); store.playing = live }
                    }
                }
                .padding(16)
            }
            if session.lines.count > 1 || groups.count > 1 {
                VStack(alignment: .leading, spacing: 14) {
                    if session.lines.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Lines")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            SourceStrip(items: session.lines.indices.map { .init(id: "\($0)", name: L10n.text("Line %@", "\($0 + 1)")) },
                                        selection: "\(session.line)") { id in
                                if let index = Int(id) { session.choose(line: index) }
                            }
                            .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                            .padding(.horizontal, -16)
                        }
                    }
                    if groups.count > 1 {
                        SourceStrip(items: groups.map { .init(id: $0, name: $0.isEmpty ? L10n.text("Ungrouped") : $0) }, selection: shown) {
                            group = $0
                        }
                        .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                        .padding(.horizontal, -16)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(items) { item in row(item, current: item.id == playing.id).id(item.id) }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 4)
                }
                .onAppear { proxy.scrollTo(playing.id, anchor: .center) }
                .onChange(of: shown) { _, _ in
                    if items.contains(where: { $0.id == playing.id }) { proxy.scrollTo(playing.id, anchor: .center) }
                    else if let first = items.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
    }

    private func row(_ item: Channel, current: Bool) -> some View {
        Button {
            guard !current else { return }
            picked()
            store.playing = item
        } label: {
            HStack(spacing: 12) {
                ChannelLogo(channel: item, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(current ? .body.weight(.semibold) : .body).lineLimit(1)
                    NowOnText(channel: item).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if current { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Brand.accent) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? Brand.accent.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
#endif
