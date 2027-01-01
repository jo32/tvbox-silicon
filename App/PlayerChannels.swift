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
}

/// The channels a group at a time, the groups in a column beside them, the playing one marked and scrolled to, with the
/// lines above. Under the picture on a phone held upright, so all of the picture stays in view (#8729); at its side on
/// an iPad and a phone held sideways, where a sheet covered it (#7302).
struct PlayerChannelsSheet: View {
    let channel: Channel
    let session: PlaybackSession
    /// At the side of the picture (`PlayerPanelDock`): what closes it. Nil in a sheet.
    var undock: (() -> Void)? = nil
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var group: String?
    /// The viewer chose a channel here: the sheet closes once it plays.
    @State private var picked = false
    /// Where the channel list is scrolled to, and whether it has finished opening there: while the anchor stays
    /// active, every row crossing it is pulled back to it as the viewer scrolls (#2561).
    @State private var position: String?
    @State private var openingAnchor: UnitPoint = .center
    @State private var settled = false
    /// Another live source being browsed in this list (#9182), loaded without leaving the player;
    /// nil shows the playing channel's own list. Picking a channel from it switches the lineup too.
    @State private var browsed: LiveLineup?
    @State private var browsedSource: LiveSource?
    @State private var browsedShelf: Store.LiveShelf?
    @State private var browsedGuide: LiveGuide?
    @State private var loadingSource: String?
    @State private var browseFailed = false
    @State private var browseTask: Task<Void, Never>?

    static let symbol = "list.bullet.rectangle"

    /// A channel picked from a list of several, or one of several lines.
    @MainActor static func offered(for channel: Channel, session: PlaybackSession, in store: Store) -> Bool {
        store.lineup(for: channel) != nil || session.lines.count > 1 || store.replayLineup(for: channel) != nil
            // The one favorite there is plays: the list it was reached from is still a tap away (#10109).
            || (store.liveShelf != nil || store.liveLineup?.isRooms == true) && store.openLineup(for: channel) != nil
    }

    /// The channel playing now.
    private var playing: Channel { store.playing ?? channel }

    private var title: String { browsed?.title ?? store.openLineup(for: playing)?.title ?? playing.name }

    /// The viewer's favorites and recent channels from every platform and playlist (#10109), while there are any.
    private var shelves: [Store.LiveShelf] {
        guard store.openLineup(for: playing) != nil || store.liveBase != nil else { return [] }
        return Store.LiveShelf.allCases.filter { $0 == store.liveShelf || !store.channels(on: $0).isEmpty }
    }
    /// The lists in the row at the top beside the shelves, and the live sources left to a menu at its end (#10961). A room
    /// has the category it was picked in, by its name, and a channel opened from a shelf only the shelves; a source picked
    /// in the menu joins them while it shows. A playlist's channel keeps every playlist in the row (#9182).
    private var lists: (row: [SourceStrip.Item], others: [LiveSource]) {
        let sources = store.liveSources, base = store.liveBase
        guard base?.lineup.isRooms ?? (store.liveShelf != nil) else {
            let list = base.flatMap { $0.source == nil ? SourceStrip.Item(id: Self.baseID, name: $0.lineup.title) : nil }
            return ((list.map { [$0] } ?? []) + sources.map { .init(id: $0.id, name: $0.name) }, [])
        }
        let from = base.map { SourceStrip.Item(id: $0.source?.id ?? Self.baseID, name: $0.lineup.title) }
        let others = sources.filter { $0.id != from?.id }
        let visiting = others.first { $0.id == loadingSource ?? browsedSource?.id }.map { SourceStrip.Item(id: $0.id, name: $0.name) }
        // The visited one first: at the end it slid in partly past the edge of the narrow panel.
        return ([visiting, from].compactMap { $0 }, others)
    }
    private static let baseID = "list:base"
    private static func id(of shelf: Store.LiveShelf) -> String { "list:" + shelf.rawValue }
    /// The list the playing channel is from.
    private var playingList: String { store.liveShelf.map(Self.id) ?? store.liveLineupSource ?? Self.baseID }
    private var shownList: String { browsed == nil ? playingList : browsedShelf.map(Self.id) ?? browsedSource?.id ?? Self.baseID }

    var body: some View {
        Group { if let undock { docked(undock) } else { sheet } }
            .onDisappear { browseTask?.cancel() }
    }

    /// A channel picked here plays with the list still open, to try the next one; a tap on the picture closes it.
    private func docked(_ close: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                Button(action: close) {
                    PlayerIcon.image("xmark").font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.14), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.text("Close"))
                .accessibilityIdentifier("player.channels.close")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            content.environment(store.guide(for: playing))
        }
        .environment(\.colorScheme, .dark)
    }

    #if os(iOS)
    /// Just under a wide picture in the middle of an upright phone.
    private static let underPicture = PresentationDetent.fraction(0.38)
    #endif

    private var sheet: some View {
        NavigationStack {
            content
                .environment(store.guide(for: playing))
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
                }
        }
        .environment(\.glassControls, true)
        #if os(iOS)
        // The lines take a row or two of it: half the screen then.
        .presentationDetents(session.lines.count > 1 ? [.medium, .large] : [Self.underPicture, .medium, .large])
        .presentationDragIndicator(.visible)
        // The picture isn't dimmed behind it.
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        #else
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 560)
        #endif
        .onChange(of: store.playing) { _, _ in if picked { dismiss() } }
    }

    private var content: some View {
        let playing = playing
        // The favorites as they are now: one may have been added or taken off while this one plays.
        let lineup = browsed ?? store.openLineup(for: playing)
        let channels = browsed?.channels ?? (store.liveShelf == .favorites ? store.channels(on: .favorites) : lineup?.channels) ?? []
        // The favorites and the recent channels are one short list, whatever each platform calls its groups.
        let whole = browsed == nil ? store.liveShelf != nil : browsedShelf != nil
        let groups = whole ? [] : lineup?.groups ?? []
        let shown = group.flatMap { groups.contains($0) ? $0 : nil } ?? (groups.contains(playing.group) ? playing.group : groups.first ?? "")
        let shelves = shelves, lists = lists, shownList = shownList
        let items = groups.count > 1 ? channels.filter { $0.group == shown } : channels
        // The lines and groups stay put above the channels: in the same scroll view, choosing a group scrolled them away.
        return VStack(spacing: 0) {
            // The other live sources (#9182): with several playlists, switching meant leaving the
            // player, opening the other source and picking a channel there. Browsing one here loads
            // its channels into this list; the playing channel keeps playing until one is picked,
            // and a source that fails to load leaves the list as it was.
            if shelves.count + lists.row.count > 1 || !lists.others.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        // They keep their place: in the row of playlists they slid out of sight as it opened on the playing one.
                        ForEach(shelves) { shelf in shelfButton(shelf, selected: loadingSource == nil && shownList == Self.id(of: shelf)) }
                        if !lists.row.isEmpty {
                            SourceStrip(items: lists.row, selection: loadingSource ?? shownList) { id in browse(id) }
                                .contentMargins(.trailing, lists.others.isEmpty ? 16 : 0, for: .scrollContent)
                                .padding(.trailing, lists.others.isEmpty ? -16 : 0)
                        }
                        if !lists.others.isEmpty {
                            Spacer(minLength: 0)
                            sourceMenu(lists.others)
                        }
                    }
                    if loadingSource != nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.text("Loading channels…")).font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if browseFailed {
                        Text(L10n.text("That source didn't load. The list is unchanged."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
            }
            if browsed == nil, let live = store.liveChannel(for: playing), store.guide(for: playing) != nil, ProgramCatchup.supports(live) || playing.replay != nil {
                HStack {
                    ProgrammeCatchupButton(channel: live, line: playing.replay == nil ? session.playlistLine : 0) {
                        picked = true; store.playing = $0
                    }
                    if playing.replay != nil {
                        Button(L10n.text("Back to Live")) { picked = true; store.playing = live }
                    }
                }
                .padding(16)
            }
            if session.lines.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("Lines")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    SourceStrip(items: store.lineNames(session.lines, of: playing).enumerated().map { .init(id: "\($0.offset)", name: $0.element) },
                                selection: "\(session.line)") { id in
                        if let index = Int(id) { session.choose(line: index) }
                    }
                    .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                    .padding(.horizontal, -16)
                    lineMemoryControls(playing)
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
            }
            HStack(spacing: 0) {
                if groups.count > 1 { groupColumn(groups, shown: shown) }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(items) { item in row(item, current: item.id == playing.id).id(item.id).onAppear { if !whole, item.id == items.last?.id { loadMore(lineup) } } }
                    }
                    .scrollTargetLayout()
                    .padding(.leading, groups.count > 1 ? 8 : 16).padding(.trailing, undock == nil ? 16 : 10)
                    .padding(.bottom, 16).padding(.top, 4)
                }
                .scrollPosition(id: $position, anchor: settled ? nil : openingAnchor)
                // Opens on the channel playing now (#7401), or on a picked group's first channel. `scrollTo` from
                // onAppear came before the sheet had laid out its lazy stack and left a long list at the top, as the
                // episode sheet found (#1173); the position is set once the list appears instead, and the anchor is
                // let go once the lazy stack has placed it, so scrolling afterwards is the viewer's.
                .task(id: shownList + "|" + shown) {
                    let target = items.first { $0.id == playing.id } ?? items.first
                    openingAnchor = target?.id == playing.id ? .center : .top
                    settled = false
                    position = target?.id
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled { settled = true }
                }
            }
            .id(shownList)
            .transition(ContinuousMotion.panelTransition)
        }
    }

    #if os(macOS)
    private static let groupWidth: CGFloat = 150
    #else
    private static let groupWidth: CGFloat = 104
    #endif

    /// The groups in a column at the side: a playlist can have dozens, which a row above the channels showed three at a
    /// time (#8729, #7302).
    private func groupColumn(_ groups: [String], shown: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(groups, id: \.self) { value in
                        let on = value == shown
                        Button { group = value } label: {
                            Text(value.isEmpty ? L10n.text("Ungrouped") : value)
                                .font(.subheadline.weight(on ? .semibold : .regular))
                                .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                .lineLimit(2).multilineTextAlignment(.center)
                                .padding(.horizontal, 6).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(on ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("player.channels.group.\(value)")
                        .id(value)
                    }
                }
                .padding(.leading, 10).padding(.bottom, 16).padding(.top, 4)
            }
            .scrollIndicators(.hidden)
            .frame(width: Self.groupWidth)
            // Once the lazy stack is laid out, as for the channels.
            .task { try? await Task.sleep(for: .milliseconds(50)); proxy.scrollTo(shown, anchor: .center) }
        }
    }

    /// Lock the line playing now, or forget the remembered line (#8326): a locked line is not replaced by an
    /// automatic memory, and forgetting brings back the playlist's own order (or the fastest measured line). The
    /// session reads and writes them in the open profile's defaults, with the same channel as it remembers lines by.
    @ViewBuilder
    private func lineMemoryControls(_ playing: Channel) -> some View {
        if playing.replay == nil, session.lines.count > 1 {
            let remembered = session.rememberedLine()
            HStack(spacing: 14) {
                Button {
                    session.setLineLocked(remembered?.locked != true)
                } label: {
                    Label(remembered?.locked == true ? L10n.text("Unlock Line") : L10n.text("Lock Line"),
                          menuIcon: "lock.fill")
                }
                .accessibilityIdentifier("player.lines.lock")
                if remembered != nil {
                    Button {
                        session.forgetRememberedLine()
                    } label: {
                        Label(L10n.text("Forget Remembered Line"), menuIcon: "arrow.counterclockwise")
                    }
                    .accessibilityIdentifier("player.lines.forget")
                }
            }
            .font(.footnote)
            .buttonStyle(.borderless)
        }
    }

    /// Loads another source's channels into this list, keeping the current list if it fails. Another choice made
    /// while one loads replaces it; the source playing goes back to its own list.
    private func browse(_ source: LiveSource) {
        guard loadingSource != source.id else { return }
        browseTask?.cancel()
        loadingSource = nil; browseFailed = false
        guard browsedSource?.id != source.id else { return }
        if let base = store.liveBase, base.source?.id == source.id { return show(base.lineup, source: source, guide: base.guide) }
        loadingSource = source.id
        browseTask = Task {
            let playlist = try? await HTTPClient().playlist(source)
            guard !Task.isCancelled else { return }
            loadingSource = nil
            guard let playlist, !playlist.channels.isEmpty else { browseFailed = true; return }
            show(LiveLineup(title: source.name, channels: playlist.channels, isRooms: source.isBuiltIn, more: LiveCatalog.pager(source)), source: source,
                 guide: LiveGuide.forPlaylist(source, named: playlist.guide, channels: playlist.channels, in: store))
        }
    }

    /// A list picked in the row at the top. The favorites, the recent channels and the list last watched from are here
    /// already; another playlist loads first.
    private func browse(_ id: String) {
        if id != playingList, let source = store.liveSources.first(where: { $0.id == id }) { return browse(source) }
        browseTask?.cancel()
        loadingSource = nil; browseFailed = false
        if id == playingList {
            show(nil)
        } else if let shelf = Store.LiveShelf.allCases.first(where: { Self.id(of: $0) == id }) {
            show(LiveLineup(title: shelf.title, channels: store.channels(on: shelf)), shelf: shelf)
        } else if let base = store.liveBase {
            show(base.lineup, source: base.source, guide: base.guide)
        }
    }

    /// The other live sources, one level down: a row of every platform hid the lists that matter here (#10961).
    private func sourceMenu(_ sources: [LiveSource]) -> some View {
        let shown = loadingSource ?? shownList
        return Menu {
            Picker(L10n.text("Switch Source"), selection: Binding(get: { shown }, set: { id in withAnimation(ContinuousMotion.settle) { browse(id) } })) {
                ForEach(sources) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
        } label: {
            // The player's own icon for it, as the shelves beside it have theirs: in words it left the category's name no room.
            PlayerIcon.image("arrow.triangle.branch").imageScale(.medium).frame(minWidth: 20)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(FilterChipStyle(selected: false))
        .fixedSize()
        .help(L10n.text("Switch Source"))
        .accessibilityLabel(L10n.text("Switch Source"))
        .accessibilityIdentifier("player.channels.sources")
    }

    private func shelfButton(_ shelf: Store.LiveShelf, selected: Bool) -> some View {
        Button { browse(Self.id(of: shelf)) } label: { PlayerIcon.image(shelf.symbol).imageScale(.medium).frame(minWidth: 20) }
            .buttonStyle(FilterChipStyle(selected: selected))
            .help(shelf.title)
            .accessibilityLabel(shelf.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("player.channels." + shelf.rawValue)
    }

    private func show(_ lineup: LiveLineup?, source: LiveSource? = nil, guide: LiveGuide? = nil, shelf: Store.LiveShelf? = nil) {
        withAnimation(ContinuousMotion.settle) {
            browsed = lineup; browsedSource = source; browsedGuide = guide; browsedShelf = shelf
            group = nil
        }
    }

    /// The platform's next page of rooms, as its page loads them on reaching the last one.
    private func loadMore(_ lineup: LiveLineup?) {
        guard let lineup, lineup.more != nil else { return }
        Task {
            guard let longer = await store.loadMoreRooms(in: lineup), browsed?.more === longer.more else { return }
            browsed = longer
        }
    }

    private func row(_ item: Channel, current: Bool) -> some View {
        Button {
            guard !current else { return }
            picked = true
            if let browsed {
                store.watch(item, in: browsed, guide: browsedGuide, source: browsedSource, shelf: browsedShelf)
                // It is the playing list now.
                self.browsed = nil; browsedSource = nil; browsedGuide = nil; browsedShelf = nil
            } else if let shelf = store.liveShelf {
                store.watch(item, on: shelf)
            } else {
                store.playing = item
            }
        } label: {
            HStack(spacing: 12) {
                ChannelLogo(channel: item, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(current ? .body.weight(.semibold) : .body).lineLimit(1)
                    NowOnText(channel: item).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if current { PlayerIcon.image("speaker.wave.2.fill").foregroundStyle(Brand.accent) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? Brand.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// The program guide in the player (#4170): the playing channel's programs a day at a time, the one on now marked with
/// how far in it is and scrolled to, over the picture as the channel list is. The player only said what's on now.
/// Past programs replay only where the playlist declares a catchup template for the channel, as Replay Programs does:
/// a guide alone never offers it. No button without a guide that has the channel.
struct PlayerGuideButton<Label: View>: View {
    let channel: Channel
    @Binding var isPresented: Bool
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    var body: some View {
        if PlayerGuideSheet.offered(for: channel, in: store) {
            Button(action: { isPresented = true }, label: label)
                .help(L10n.text("Program Guide"))
                .accessibilityLabel(L10n.text("Program Guide"))
                .accessibilityIdentifier("player.guide")
        }
    }
}

/// Back to the channel's live picture while one of its past programs replays (#4170), in the player's own controls:
/// the way back was only in the channel list.
struct PlayerBackToLiveButton<Label: View>: View {
    let channel: Channel
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    @MainActor static func offered(for channel: Channel, in store: Store) -> Bool {
        channel.replay != nil && store.liveChannel(for: channel) != nil
    }

    var body: some View {
        if channel.replay != nil, let live = store.liveChannel(for: channel) {
            Button(action: { store.playing = live }, label: label)
                .help(L10n.text("Back to Live"))
                .accessibilityLabel(L10n.text("Back to Live"))
                .accessibilityIdentifier("player.backToLive")
        }
    }
}

extension View {
    /// The program guide, on a view that stays while the player's controls come and go, as the channel list is.
    func playerGuideSheet(isPresented: Binding<Bool>, channel: Channel, session: PlaybackSession) -> some View {
        modifier(PlayerSheetPresentation(isPresented: isPresented) { PlayerGuideSheet(channel: channel, session: session).playerSheet() })
    }
}

/// Half the screen on a phone, so the picture stays in view.
struct PlayerGuideSheet: View {
    let channel: Channel
    let session: PlaybackSession
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    static let symbol = "calendar"

    /// A channel whose playlist's guide has its programs (a per-channel address may: it's asked when the guide opens),
    /// or one of its programs replaying.
    @MainActor static func offered(for channel: Channel, in store: Store) -> Bool {
        guard let guide = store.guide(for: channel), let live = store.liveChannel(for: channel) else { return false }
        if case .perChannel = guide.address { return true }
        return channel.replay != nil || guide.loadingXMLTV || guide.schedule(for: live)?.isEmpty == false
    }

    /// The channel playing now.
    private var playing: Channel { store.playing ?? channel }

    var body: some View {
        let playing = playing
        let live = store.liveChannel(for: playing)
        NavigationStack {
            Group {
                if let guide = store.guide(for: playing), let live {
                    PlayerGuideList(guide: guide, live: live, playing: playing, line: session.playlistLine)
                } else {
                    EmptyResults(symbol: Self.symbol, title: L10n.text("No Programs"), fills: true)
                }
            }
            .navigationTitle(live?.name ?? playing.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .environment(\.glassControls, true)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 560)
        #endif
        // A program picked here, or live again: the sheet makes way for the picture.
        .onChange(of: store.playing) { _, _ in dismiss() }
    }
}

/// One channel's guide: the days it has, then the picked day's programs.
private struct PlayerGuideList: View {
    let guide: LiveGuide
    let live: Channel
    let playing: Channel
    /// The line playing, whose catchup template replays when it has one.
    let line: Int
    @Environment(Store.self) private var store
    @State private var day: Date?
    /// A per-channel address's answer for the day shown; an XMLTV guide's schedule is read as it loads.
    @State private var fetched: (request: ScheduleRequest, programmes: [Programme])?
    /// The program picked had left the provider's replay window.
    @State private var expired = false

    private var calendar: Calendar { ProgrammeCatchupModel.calendar(for: guide) }

    private struct ScheduleRequest: Hashable {
        let channel: LiveGuide.RowRequestID
        let day: Date
    }

    private var scheduleRequest: ScheduleRequest { ScheduleRequest(channel: guide.rowRequestID(for: live), day: shown) }

    /// An XMLTV guide's days for the channel (it keeps the past days its catchup declares), today among them; a
    /// per-channel address's days are those Replay Programs asks it for. Oldest first, as a day strip reads.
    private var days: [Date] {
        let today = calendar.startOfDay(for: Date())
        guard case .xmltv = guide.address else { return ProgrammeCatchupModel.days(for: live, guide: guide).reversed() }
        var days = Set((guide.schedule(for: live) ?? []).map { calendar.startOfDay(for: $0.start) })
        days.insert(today)
        return days.sorted()
    }

    /// The day picked, else the replaying program's, else today.
    private var shown: Date {
        day ?? playing.replay.map { calendar.startOfDay(for: $0.start) } ?? calendar.startOfDay(for: Date())
    }

    /// The day's programs in order (one that runs past midnight is on both days); nil while asked for.
    private var programmes: [Programme]? {
        let schedule: [Programme]?
        if case .xmltv = guide.address {
            schedule = guide.schedule(for: live) ?? (guide.loadingXMLTV ? nil : [])
        } else {
            schedule = fetched.flatMap { $0.request == scheduleRequest ? $0.programmes : nil }
        }
        guard let schedule, let end = calendar.date(byAdding: .day, value: 1, to: shown) else { return schedule }
        return schedule.filter { $0.start < end && $0.end > shown }.sorted { $0.start < $1.start }
    }

    /// The line to replay from: the one playing when it declares catchup, else the first that does.
    private var replayLine: Int {
        let lines = live.lines.indices.filter { ProgramCatchup.supports(live, line: $0) }
        let current = playing.replay == nil ? line : 0
        return lines.contains(current) ? current : lines.first ?? 0
    }

    var body: some View {
        let days = days, request = scheduleRequest
        VStack(spacing: 0) {
            header
            if days.count > 1 {
                SourceStrip(items: days.map { .init(id: Self.key($0), name: ProgrammeCatchupModel.title(of: $0, in: calendar)) },
                            selection: Self.key(request.day)) { id in
                    day = days.first { Self.key($0) == id }; expired = false
                }
                .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                .padding(.top, 12).padding(.bottom, 4)
            }
            TimelineView(.everyMinute) { context in list(at: context.date) }
                .frame(maxHeight: .infinity)
        }
        .task(id: request) {
            guard case .perChannel = guide.address else { return }
            let answer = await guide.programmes(for: live, on: request.day)
            if !Task.isCancelled { fetched = (request, answer) }
        }
        #if DEBUG
        // `-qaGuideReplay <hours>` replays, once, the program on that many hours ago, as a tap on its row does (#4170).
        .task {
            let hours = UserDefaults.standard.double(forKey: "qaGuideReplay")
            guard hours > 0, !Self.qaReplayed, playing.replay == nil else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let programme = guide.schedule(for: live)?.now(at: Date().addingTimeInterval(-hours * 3600)) else { return }
            Self.qaReplayed = true
            pick(programme, goesLive: false)
        }
        #endif
    }

    /// Live again, or the program replayed when it still can be.
    private func pick(_ programme: Programme, goesLive: Bool) {
        if goesLive { store.playing = live }
        else if let replay = ProgramCatchup.replay(live, programme: programme, line: replayLine) { store.playing = replay }
        else { expired = true }
    }

    #if DEBUG
    @MainActor private static var qaReplayed = false
    #endif

    private static func key(_ day: Date) -> String { "\(Int(day.timeIntervalSince1970))" }

    /// What replays and the way back to live, or how to replay; nothing for a channel without catchup.
    @ViewBuilder private var header: some View {
        if let replay = playing.replay {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Replaying")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(replay.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { store.playing = live } label: {
                    Label(L10n.text("Back to Live"), systemImage: "dot.radiowaves.left.and.right")
                }
                .controlButton(prominent: true)
                .accessibilityIdentifier("player.guide.backToLive")
            }
            .padding(.horizontal, 16).padding(.top, 14)
        } else if ProgramCatchup.supports(live) {
            Label(L10n.text("Choose a program that has ended to replay it."), systemImage: "clock.arrow.circlepath")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 14)
        }
        if expired {
            Text(L10n.text("This program can no longer be replayed.")).font(.footnote).foregroundStyle(Brand.amber)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 8)
        }
    }

    @ViewBuilder private func list(at date: Date) -> some View {
        if let programmes {
            if programmes.isEmpty {
                EmptyResults(symbol: PlayerGuideSheet.symbol, title: L10n.text("No Programs"),
                             message: L10n.text("The program guide has nothing for this channel on this date."), fills: true)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        // A day is a few dozen rows: laid out at once, so the scroll lands where it's sent.
                        VStack(spacing: 4) {
                            ForEach(programmes, id: \.self) { row($0, at: date).id($0) }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                    }
                    // After the sheet's first layout: sent on appear, the scroll was lost.
                    .task(id: shown) {
                        try? await Task.sleep(for: .milliseconds(80))
                        scroll(proxy, programmes, at: date)
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// To the program replaying, else the one on now, else the day's first.
    private func scroll(_ proxy: ScrollViewProxy, _ programmes: [Programme], at date: Date) {
        let replay = playing.replay
        if let target = programmes.first(where: { $0.start == replay?.start && $0.end == replay?.end })
            ?? programmes.now(at: date) {
            proxy.scrollTo(target, anchor: .center)
        } else if let first = programmes.first {
            proxy.scrollTo(first, anchor: .top)
        }
    }

    @ViewBuilder private func row(_ programme: Programme, at date: Date) -> some View {
        let onNow = programme.start <= date && date < programme.end
        let replaying = playing.replay.map { $0.start == programme.start && $0.end == programme.end } ?? false
        // Checked again when picked: the list can outlive the replay window.
        let replayable = !onNow && !replaying && ProgramCatchup.replay(live, programme: programme, line: replayLine, now: date) != nil
        // While a program replays, the one on now is the way back to live.
        let goesLive = onNow && playing.replay != nil
        let marked = replaying || onNow && playing.replay == nil
        let label = HStack(spacing: 12) {
            Text(programme.start, format: .dateTime.hour().minute()).monospacedDigit()
                .foregroundStyle(.secondary).frame(minWidth: 46, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(programme.title).font(marked ? .body.weight(.semibold) : .body).lineLimit(2)
                    .foregroundStyle(programme.end <= date && !replayable && !replaying ? HierarchicalShapeStyle.secondary : .primary)
                if onNow {
                    ProgressView(value: date.timeIntervalSince(programme.start), total: max(1, programme.end.timeIntervalSince(programme.start)))
                        .tint(Brand.accent)
                }
            }
            Spacer(minLength: 8)
            if replaying {
                PlayerIcon.image("play.fill").foregroundStyle(Brand.accent).accessibilityLabel(L10n.text("Replaying"))
            } else if onNow {
                Text(L10n.text("Now On")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
            } else if replayable {
                PlayerIcon.image("clock.arrow.circlepath").foregroundStyle(Brand.accent).accessibilityLabel(L10n.text("Replay Programs"))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(marked ? Brand.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(marked ? .isSelected : [])
        if goesLive || replayable {
            Button { pick(programme, goesLive: goesLive) } label: { label }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.guide.programme")
        } else {
            label
        }
    }
}
#endif
