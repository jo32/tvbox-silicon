import SwiftUI
import TVCore

/// The title on the other sources, for Change Source in the player (#3981), on a title's page, and for automatic
/// source switching when playback fails (`Store.autoSwitchSourceAfterFailure`, #6967): a search of its own, as
/// Discover's title page runs (`DiscoverSources`), so the Search tab's results stay as they were. The source being
/// watched is left out. The search itself runs on Apple TV too; only the sheets below are not there.
@MainActor @Observable final class PlayerSources {
    let search = SearchModel()
    /// The other sources' copies of the title, best first (`SourceTitleMatch.ranked`).
    private(set) var matches: [SourceTitleMatch.Candidate] = []
    @ObservationIgnored private var found: [SourceTitleMatch.Candidate] = []
    @ObservationIgnored private var order: [String: Int] = [:]
    @ObservationIgnored private var followsOwnOrder = false
    @ObservationIgnored private var started = false
    var finished: Bool { search.total > 0 && search.completed >= search.total }

    func start(_ store: Store, name: String, year: String?, playing site: String) {
        guard !started, let config = store.subscription else { return }
        started = true
        let wanted = SourceTitleMatch.Wanted(names: [name], year: year.flatMap { Int($0.prefix(4)) })
        order = Dictionary(store.recommendationSites(config).enumerated().map { ($1.key, $0) }) { first, _ in first }
        followsOwnOrder = store.sourceOrder.enabled
        search.order = store.sourceOrder
        search.onResult = { [weak self] result in
            guard let self, result.site.key != site, let videos = result.page?.videos, !videos.isEmpty else { return }
            let more = SourceTitleMatch.candidates(videos, site: result.site, wanted: wanted)
            guard !more.isEmpty else { return }
            self.found += more
            self.matches = SourceTitleMatch.ranked(self.found, sourceOrder: self.order, followsOwnOrder: self.followsOwnOrder)
        }
        // As Discover's title page: listening sources and sources left out of search aren't asked (#2293, #1552).
        search.search(name, config: config) { [store] candidate in
            candidate.key == site || store.leftOutOfSearch(candidate, origin: config.origin) || AudioSources.isCandidate(candidate, origin: config.origin)
        }
    }

    func stop() { search.stop() }
}

#if !os(tvOS)
extension View {
    /// Change Source's sheet over the player, on a view that stays while the controls come and go.
    func playerSourcesSheet(isPresented: Binding<Bool>, channel: Channel) -> some View {
        modifier(PlayerSheetPresentation(isPresented: isPresented) { PlayerSourcesSheet(channel: channel).playerSheet() })
    }
}

/// Change Source's list, the player's (`PlayerSourcesSheet`) and a title page's (`DetailSourcesSheet`) alike: the other
/// sources that have the title, best first, and Search Other Sources for a copy listed under another name. Half the
/// screen on a phone. What choosing does is the caller's.
struct SourceMatchesSheet: View {
    let sources: PlayerSources
    /// Why the last choice didn't play, above the list.
    var error: String? = nil
    /// The copy being switched to: its row spins and the others wait.
    var switching: String? = nil
    /// Stops the switch in flight, where the caller has one to stop.
    var cancelSwitch: (() -> Void)? = nil
    let choose: (SourceTitleMatch.Candidate) -> Void
    let searchAll: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// How the copies line up (#5707): as ranked, largest file first, or sharpest picture first — read from
    /// what each copy's title and note already say, so no source is asked anything more.
    @AppStorage("sourceCopiesSort") private var sort = "ranked"
    private func words(_ match: SourceTitleMatch.Candidate) -> String { match.video.name + " " + match.video.remarks }
    private var shown: [SourceTitleMatch.Candidate] {
        switch sort {
        case "largest":
            return VideoQualityHint.largestFirst(sources.matches, text: words)
        case "sharpest":
            return VideoQualityHint.sorted(sources.matches, titles: { [words($0)] },
                                           sources: { [$0.site.name] })
        default:
            return sources.matches
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.secondary)
                }
                if switching != nil, let cancelSwitch {
                    // The way out of a switch that is taking too long, short of killing the app (#9030).
                    Button(L10n.text("Cancel Switching"), role: .cancel) { cancelSwitch() }
                        .accessibilityIdentifier("player.sources.cancelSwitch")
                }
                Section {
                    ForEach(shown) { match in row(match) }
                } footer: {
                    if !sources.finished {
                        HStack(spacing: 8) {
                            ProgressView().appControlSize(.small)
                            Text(L10n.text("Searched %lld of %lld sources", sources.search.completed, sources.search.total))
                        }
                    } else if sources.matches.isEmpty {
                        Text(L10n.text("No other source has this title."))
                    }
                }
                Section {
                    Button(action: searchAll) { Label(L10n.text("Search Other Sources"), systemImage: "magnifyingglass") }
                        .accessibilityIdentifier("player.sources.searchAll")
                }
            }
            // Cancel Switching comes in over the row just tapped, which moves down for it.
            .animation(ContinuousMotion.rows, value: switching != nil)
            .navigationTitle(L10n.text("Change Source"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
                if sources.matches.count > 1 {
                    ToolbarItem(placement: .automatic) {
                        Menu {
                            Picker(L10n.text("Sort By"), selection: Binding(get: { sort }, set: { value in withAnimation(ContinuousMotion.rows) { sort = value } })) {
                                Label(L10n.text("Best Match"), menuIcon: "text.magnifyingglass").tag("ranked")
                                Label(L10n.text("Largest File"), menuIcon: "internaldrive").tag("largest")
                                Label(L10n.text("Sharpest Picture"), menuIcon: "sparkles").tag("sharpest")
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label(L10n.text("Sort By"), toolbarIcon: "arrow.up.arrow.down")
                        }
                        .accessibilityIdentifier("player.sources.sort")
                    }
                }
            }
        }
        .environment(\.glassControls, true)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 520)
        #endif
    }

    private func row(_ match: SourceTitleMatch.Candidate) -> some View {
        let spinning = switching == match.id
        return Button { choose(match) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.site.name).font(.body).foregroundStyle(.primary).lineLimit(1)
                    // The copy's own name can run to a whole filename (netdisk sources), so it gets two lines of
                    // its own and the remarks — episode, quality, what tells copies apart — a line under it,
                    // instead of trailing the name on one line where truncation always ate them (#5988).
                    if !match.video.name.isEmpty {
                        Text(match.video.name).font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(2).multilineTextAlignment(.leading)
                    }
                    // How long the copy runs, when its source said (#11827): a trailer and the feature
                    // itself look alike here, and the search page already tells them apart this way (#7409).
                    let detail = [match.video.remarks, match.video.durationMinutes.map { L10n.text("%lld min", $0) } ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · ")
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if spinning { ProgressView().appControlSize(.small) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(switching != nil && !spinning)
        .accessibilityIdentifier("player.sources.option")
    }
}

/// Change Source in the player (#3981), like its Episodes: choosing a source plays the same episode from it in the same
/// player, from where it was, so the picture stays in view.
struct PlayerSourcesSheet: View {
    let channel: Channel
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var sources = PlayerSources()
    @State private var picked = false

    /// Only for a source's video: a drive's file or a link has no title to look for.
    @MainActor static func offered(for channel: Channel, in store: Store) -> Bool {
        guard store.subscription != nil, store.catalog(for: channel) != nil, let name = channel.historyContext?.videoName else { return false }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        SourceMatchesSheet(sources: sources, error: store.sourceSwitchError, switching: store.switchingSource,
                           cancelSwitch: { store.cancelSourceSwitch() }) { match in
            guard let playing = store.playing, store.switchingSource == nil else { return }
            picked = true
            // The engine-aware position: an mpv/AetherEngine file's AVPlayer stays empty at zero.
            let seconds = PlaybackSession.current?.currentSeconds
            store.switchSource(to: match, from: playing, position: seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        } searchAll: {
            let name = channel.historyContext?.videoName ?? channel.name
            store.cancelSourceSwitch()
            store.playing = nil
            store.searchVideos(name)
        }
        .task {
            store.sourceSwitchError = nil
            guard let context = channel.historyContext else { return }
            sources.start(store, name: context.videoName, year: context.year, playing: context.sourceKey)
        }
        .onDisappear { sources.stop() }
        // The other source plays: the sheet has done its job.
        .onChange(of: store.playing) { _, _ in if picked { dismiss() } }
    }
}

/// Change Source on a title's page: the player's list over the page, so another source's copy is a tap away and the page
/// stays where it was. What was chosen happens once the sheet has gone (`VideoDetailView`): a source opens its own page
/// for the title on top of this one, Search Other Sources searches every source as the button always did.
struct DetailSourcesSheet: View {
    let name: String
    let year: String?
    /// The source of the page, left out.
    let site: String
    let choose: (SourceTitleMatch.Candidate) -> Void
    let searchAll: () -> Void
    @Environment(Store.self) private var store
    @State private var sources = PlayerSources()

    var body: some View {
        SourceMatchesSheet(sources: sources, choose: choose, searchAll: searchAll)
            .task { sources.start(store, name: name, year: year, playing: site) }
            .onDisappear { sources.stop() }
    }
}
#endif
