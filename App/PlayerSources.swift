import SwiftUI
import TVCore

/// The title on the other sources, for Change Source in the player (#3981): a search of its own, as Discover's title page
/// runs (`DiscoverSources`), so the Search tab's results stay as they were. The source playing is left out.
@MainActor @Observable final class PlayerSources {
    let search = SearchModel()
    /// The other sources' copies of the title, best first (`SourceTitleMatch.ranked`).
    private(set) var matches: [SourceTitleMatch.Candidate] = []
    @ObservationIgnored private var found: [SourceTitleMatch.Candidate] = []
    @ObservationIgnored private var order: [String: Int] = [:]
    @ObservationIgnored private var started = false
    var finished: Bool { search.total > 0 && search.completed >= search.total }

    func start(_ store: Store, name: String, year: String?, playing site: String) {
        guard !started, let config = store.subscription else { return }
        started = true
        let wanted = SourceTitleMatch.Wanted(names: [name], year: year.flatMap { Int($0.prefix(4)) })
        order = Dictionary(store.recommendationSites(config).enumerated().map { ($1.key, $0) }) { first, _ in first }
        search.order = store.sourceOrder
        search.onResult = { [weak self] result in
            guard let self, result.site.key != site, let videos = result.page?.videos, !videos.isEmpty else { return }
            let more = SourceTitleMatch.candidates(videos, site: result.site, wanted: wanted)
            guard !more.isEmpty else { return }
            self.found += more
            self.matches = SourceTitleMatch.ranked(self.found, sourceOrder: self.order)
        }
        // As Discover's title page: listening sources and sources left out of search aren't asked (#2293, #1552).
        search.search(name, config: config) { [store] candidate in
            candidate.key == site || store.leftOutOfSearch(candidate, origin: config.origin) || AudioSources.isCandidate(candidate)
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

#endif

/// Change Source from a title's detail page: the other sources for the title in a sheet over
/// the page, instead of handing the title to Search and leaving the page. Choosing a source
/// opens its detail.
struct DetailSourceSheet: View {
    let name: String
    let year: String?
    let current: String
    let onPick: (SourceTitleMatch.Candidate) -> Void

    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var sources = PlayerSources()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(sources.matches) { match in row(match) }
                    if sources.matches.isEmpty {
                        HStack(spacing: 10) {
                            if !sources.finished { ProgressView() }
                            Text(L10n.text(sources.finished ? "No other source has this title." : "Searching other sources…"))
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    if !sources.finished {
                        Text(L10n.text("Searched %lld of %lld sources", sources.search.completed, sources.search.total)).font(.footnote)
                    }
                }
            }
            .navigationTitle(L10n.text("Change Source"))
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
        #elseif os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 520)
        #endif
        .task { sources.start(store, name: name, year: year, playing: current) }
        .onDisappear { sources.stop() }
    }

    private func row(_ match: SourceTitleMatch.Candidate) -> some View {
        Button { onPick(match)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.site.name).font(.body).foregroundStyle(.primary).lineLimit(1)
                    let detail = [match.video.name, match.video.remarks].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Change Source in the player (#3981), like its Episodes: the other sources that have the title, and choosing one plays
/// the same episode from it in the same player, from where it was. Half the screen on a phone, so the picture stays in
/// view. Search All Sources is still there, for a copy listed under another name.
#if !os(tvOS)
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
        NavigationStack {
            List {
                if let error = store.sourceSwitchError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(sources.matches) { match in row(match) }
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
                    Button {
                        let name = channel.historyContext?.videoName ?? channel.name
                        store.cancelSourceSwitch()
                        store.playing = nil
                        store.searchVideos(name)
                    } label: { Label(L10n.text("Search Other Sources"), systemImage: "magnifyingglass") }
                    .accessibilityIdentifier("player.sources.searchAll")
                }
            }
            .navigationTitle(L10n.text("Change Source"))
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
        .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 520)
        #endif
        .task {
            store.sourceSwitchError = nil
            guard let context = channel.historyContext else { return }
            sources.start(store, name: context.videoName, year: context.year, playing: context.sourceKey)
        }
        .onDisappear { sources.stop() }
        // The other source plays: the sheet has done its job.
        .onChange(of: store.playing) { _, _ in if picked { dismiss() } }
    }

    private func row(_ match: SourceTitleMatch.Candidate) -> some View {
        let switching = store.switchingSource == match.id
        return Button {
            guard let playing = store.playing, store.switchingSource == nil else { return }
            picked = true
            let seconds = PlaybackSession.current?.player.currentTime().seconds
            store.switchSource(to: match, from: playing, position: seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        } label: {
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
                    if !match.video.remarks.isEmpty {
                        Text(match.video.remarks).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if switching { ProgressView().appControlSize(.small) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.switchingSource != nil && !switching)
        .accessibilityIdentifier("player.sources.option")
    }
}
#endif
