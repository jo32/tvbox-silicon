import SwiftUI
import TVCore

/// Watched titles, newest first: resume where you left off, or select titles to remove.
struct PlaybackHistoryView: View {
    @Environment(Store.self) private var store
    @State private var query = ""
    /// All, only videos, or only music (#6933).
    @State private var kind = HistoryKind.all
    /// The one source the page is narrowed to (#10816); nil shows them all.
    @State private var pickedSource: String?
    @State private var managing = false
    @State private var selected = Set<String>()
    #if !os(tvOS)
    @StoredSetting(HistoryPosterSize.key) private var posterSize = HistoryPosterSize.medium
    #endif
    #if os(iOS)
    @State private var selectionFrames: [String: CGRect] = [:]
    @State private var swipe: HistorySwipeSelection?
    @State private var ignoredSwipe = false
    /// When a swipe last selected, so the tap a short one ends in doesn't undo it.
    @State private var lastSwipe = Date.distantPast
    @GestureState private var swiping = false
    private static let selectionSpace = "historySelection"
    #endif
    @State private var confirmsDelete = false
    @State private var deletionIDs = Set<String>()
    /// Clear Recent History's span start: other sources' lines merged into a cleared line stay when watched before it.
    @State private var deletionSince: Date?
    private var history: PlaybackHistory { store.playbackHistory }
    private var visibleEntries: [PlaybackHistoryEntry] {
        guard let pickedSource else { return store.visibleHistory }
        return HistorySourcePick.filter(store.unmergedHistory, source: pickedSource)
    }
    /// Whether `visibleEntries` holds every source's lines merged, so removing one takes the folded ones too.
    private var removesFolded: Bool { pickedSource == nil }
    private var hasEligibleHistory: Bool {
        history.entries.contains { !store.hiddenSources.contains($0.context) }
    }
    private var entries: [PlaybackHistoryEntry] {
        visibleEntries.filter { kind.keeps($0, store: store) }
            .filter { query.isEmpty || $0.context.videoName.localizedCaseInsensitiveContains(query) || $0.context.sourceName.localizedCaseInsensitiveContains(query) }
    }
    /// The shown entries under the day each was last watched, newest day first; entries already run
    /// newest first, so each day's titles keep their order.
    private var dayGroups: [(day: Date, entries: [PlaybackHistoryEntry])] {
        var groups: [(day: Date, entries: [PlaybackHistoryEntry])] = []
        for entry in entries {
            let day = Calendar.current.startOfDay(for: entry.updatedAt)
            if groups.last?.day == day { groups[groups.count - 1].entries.append(entry) }
            else { groups.append((day, [entry])) }
        }
        return groups
    }
    /// "Today", "Yesterday", else the weekday and date, with the year once it isn't this one.
    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return L10n.text("Today") }
        if calendar.isDateInYesterday(day) { return L10n.text("Yesterday") }
        if calendar.component(.year, from: day) == calendar.component(.year, from: Date()) {
            return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }
    /// The day in a glass capsule that stays at the top while its titles scroll by, as the Following
    /// Calendar's week heading does.
    private func dayHeader(_ day: Date) -> some View {
        Text(dayTitle(day)).font(.system(size: 15, weight: .bold)).lineLimit(1)
            .padding(.horizontal, 14).frame(height: 34)
            .glassSurface(.regular, in: Capsule())
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("history.day")
    }
    /// Whether the history holds more than one kind, so splitting them helps (#6933, #3059).
    private var showsKindFilter: Bool {
        let kinds = [HistoryKind.videos, .music, .audiobooks].filter { kind in
            visibleEntries.contains { kind.keeps($0, store: store) }
        }
        return kinds.count > 1
    }

    var body: some View {
        Group {
            // A history with titles hidden from view by source (#4497) keeps the page, so its sources can be shown again.
            if !hasEligibleHistory {
                EmptyPage(symbol: AppSection.history.icon, title: L10n.text("No Playback History Yet"),
                          message: L10n.text("Videos you watch appear here, ready to pick up where you left off."),
                          action: L10n.text("Browse Sources"), actionSymbol: AppSection.sites.icon, perform: { store.section = .sites })
            } else {
                content.browseSearchable(text: $query, prompt: L10n.text("Search history"))
            }
        }
        .screenBackdrop()
        .historyDetailsDestination()
        .tabTitle(L10n.text("Playback History"))
        #if !os(tvOS)
        // The page's actions live in the bar and, while managing, on a floating bar: both are the system's Liquid Glass.
        .toolbar { if hasEligibleHistory { barActions } }
        .safeAreaInset(edge: .bottom, spacing: 0) { if managing { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .animation(.smooth(duration: 0.25), value: managing)
        #endif
        .onChange(of: visibleEntries.isEmpty) { _, empty in if empty { managing = false; selected.removeAll() } }
        // Once only music or only videos is left, the chips go and everything shows again (#6933).
        .onChange(of: showsKindFilter) { _, shown in if !shown { kind = .all } }
        // The source's last line went, or its history was hidden: everything shows again.
        .onChange(of: pickedSource != nil && visibleEntries.isEmpty) { _, gone in if gone { pickedSource = nil } }
        #if DEBUG
        // `-qaManageHistory 1` opens the page already managing, with the first two titles selected.
        .onAppear {
            if UserDefaults.standard.bool(forKey: "qaManageHistory") { managing = true; selected = Set(entries.prefix(2).map(\.id)) }
        }
        #endif
        // Leaving the page gives up a title still being prepared.
        .onDisappear { if store.playing == nil { store.cancelResume() } }
        #if os(tvOS)
        .historyDeleteConfirmation(isPresented: $confirmsDelete, perform: deleteChosen)
        #endif
    }

    private func deleteChosen() {
        withAnimation(ContinuousMotion.rows) { store.removeHistory(deletionIDs, since: deletionSince, folded: removesFolded) }; selected.subtract(deletionIDs); deletionIDs.removeAll()
        deletionSince = nil
    }

    /// The poster grid at the chosen size (#6227); the TV keeps its one size.
    private var columns: [GridItem] {
        #if os(tvOS)
        Layout.posterColumns
        #else
        [GridItem(.adaptive(minimum: posterSize.minimumWidth(standard: Layout.posterMin)), spacing: Layout.gridSpacing, alignment: .top)]
        #endif
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if let error = history.persistenceError {
                    StatusNotice(text: L10n.text("Unable to save playback history: %@", error))
                }
                #if !os(tvOS)
                if pickedSource != nil, let first = visibleEntries.first {
                    // A tap shows every source again.
                    Chip(title: HistorySourcePick.sources([first])[0].name, selected: true, symbol: "xmark") {
                        selected.removeAll(); pickedSource = nil
                    }
                    .accessibilityHint(L10n.text("Removes this filter"))
                    .accessibilityIdentifier("history.source.picked")
                }
                #endif
                if showsKindFilter { kindFilter }
                header
                // Grouped by the day each title was last watched, the day staying at the top while its
                // titles scroll by, so a title from a few days ago can be found by its date (#11873, #11800).
                LazyVGrid(columns: columns, spacing: Layout.gridRowSpacing, pinnedViews: [.sectionHeaders]) {
                    ForEach(dayGroups, id: \.day) { group in
                        Section {
                            ForEach(group.entries) { entry in
                                HistoryCard(entry: entry, selection: managing ? selected.contains(entry.id) : nil, details: true,
                                            removesFolded: removesFolded,
                                            action: managing ? { tap(entry) } : nil)
                                #if os(iOS)
                                .background {
                                    if managing {
                                        GeometryReader { geometry in
                                            Color.clear.preference(key: SelectionFrames.self,
                                                value: [entry.id: geometry.frame(in: .named(Self.selectionSpace))])
                                        }
                                    }
                                }
                                #endif
                            }
                        } header: {
                            dayHeader(group.day)
                        }
                    }
                }
                #if os(iOS)
                .onPreferenceChange(SelectionFrames.self) { selectionFrames = $0 }
                .modifier(SwipeSelectionGesture(active: managing, space: Self.selectionSpace, fallback: selectionSwipe, changed: { selectionMoved(from: $0, to: $1) }) {
                    swipe = nil; ignoredSwipe = false
                })
                // Around the gesture too, which reads its places in it.
                .coordinateSpace(name: Self.selectionSpace)
                .onChange(of: swiping) { _, active in
                    if !active { swipe = nil; ignoredSwipe = false }
                }
                .onChange(of: entries.map(\.id)) {
                    // A new filter/profile or changed history invalidates the hit targets for this drag.
                    if swiping { swipe = nil; ignoredSwipe = true }
                }
                .onChange(of: managing) {
                    swipe = nil
                    if swiping { ignoredSwipe = true }
                }
                #endif
                .tvFocusSection()
            }
            .pageContainer()
        }
    }

    #if os(iOS)
    /// Begin with a horizontal swipe on a card in Manage mode; a vertical drag remains a normal scroll.
    /// Once the direction has been chosen, every crossed card has the starting card's new selection state.
    private var selectionSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named(Self.selectionSpace))
            .updating($swiping) { _, active, _ in active = true }
            .onChanged { value in
                let sideways = abs(value.translation.width) > abs(value.translation.height) * 1.4
                selectionMoved(from: value.startLocation, to: value.location, sideways: sideways)
            }
    }

    private func selectionMoved(from start: CGPoint, to point: CGPoint, sideways: Bool = true) {
        guard managing, !ignoredSwipe else { return }
        if swipe == nil {
            guard sideways,
                  let id = selectionFrames.first(where: { $0.value.contains(start) })?.key else {
                ignoredSwipe = true
                return
            }
            swipe = HistorySwipeSelection(start: start, adding: !selected.contains(id))
        }
        if var current = swipe {
            current.visit(point, frames: selectionFrames, eligible: Set(entries.map(\.id)), selected: &selected)
            swipe = current
            lastSwipe = Date()
        }
    }
    #endif

    /// All, Videos and Music, so music played from a listening source doesn't bury the videos watched (#6933).
    private var kindFilter: some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(HistoryKind.allCases) { choice in
                        Chip(title: choice.title, selected: kind == choice) { kind = choice }
                            .accessibilityIdentifier("history.kind." + choice.rawValue)
                    }
                }
            }.padding(.vertical, 4)
        }
        .tvFocusSection()
    }

    /// Count and actions on one line, or actions under the count when a phone is too narrow;
    /// managing swaps them for selection actions.
    private var header: some View {
        #if os(tvOS)
        let title = SectionHeader(title: L10n.text("%lld titles", entries.count))
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                title
                Spacer(minLength: 12)
                actions
            }
            VStack(alignment: .leading, spacing: 12) {
                title
                HStack(spacing: 10) { actions }
            }
        }
        .tvFocusSection()
        #else
        // A quiet count: the actions are in the bar.
        Text(L10n.text("%lld titles", entries.count)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            .monospacedDigit().contentTransition(.numericText())
        #endif
    }

    #if !os(tvOS)
    /// Opening this page quits the app on macOS 15 (#8851, #8874), since the version that gave the bar the sources' own
    /// button, whose picture AppKit could not find there (`MenuIcon.toolbarImage`). There the sources are in the More
    /// menu instead.
    private static let sourcesInMore: Bool = {
        #if os(macOS)
        if #available(macOS 26, *) { return false }
        return true
        #else
        return false
        #endif
    }()

    @ToolbarContentBuilder private var barActions: some ToolbarContent {
        if managing {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("Done")) { managing = false; selected.removeAll() }.accessibilityIdentifier("history.manage")
            }
        } else {
            if !Self.sourcesInMore { ToolbarItem(placement: .primaryAction) { HistorySourceFilterMenu(picked: $pickedSource) } }
            ToolbarItem(placement: .primaryAction) {
                Button(L10n.text("Manage history"), systemImage: "checklist") { managing = true }.accessibilityIdentifier("history.manage")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if Self.sourcesInMore {
                        HistorySourceFilterMenu(picked: $pickedSource)
                        Divider()
                    }
                    posterSizeMenu
                    Divider()
                    recentClearButtons
                    Divider()
                    Button(L10n.text("Clear history"), menuIcon: "trash", role: .destructive) {
                        deletionIDs = Set(visibleEntries.map(\.id)); deletionSince = nil; confirmsDelete = true
                    }
                } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                .historyDeleteConfirmation(isPresented: $confirmsDelete, perform: deleteChosen)
            }
        }
    }

    /// Large, Medium or Small posters (#6227).
    private var posterSizeMenu: some View {
        Picker(L10n.text("Poster Size"), menuIcon: "square.grid.3x3", selection: $posterSize) {
            ForEach(HistoryPosterSize.allCases) { size in
                switch size {
                case .large: Text(L10n.text("Large")).tag(size)
                case .medium: Text(L10n.text("Medium")).tag(size)
                case .small: Text(L10n.text("Small")).tag(size)
                }
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("history.posterSize")
    }

    /// Select all and delete, floating over the grid while managing.
    private var selectionBar: some View {
        let all = !entries.isEmpty && selected.isSuperset(of: entries.map(\.id))
        return GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                Button(L10n.text(all ? "Deselect All" : "Select all")) { selected = all ? [] : Set(entries.map(\.id)) }
                    .controlButton().accessibilityIdentifier("history.selectAll")
                Button { deletionIDs = selected; deletionSince = nil; confirmsDelete = true } label: {
                    Label(L10n.text("Delete selected (%lld)", selected.count), systemImage: "trash").lineLimit(1).fixedSize()
                }
                .controlButton(prominent: true).disabled(selected.isEmpty).accessibilityIdentifier("history.deleteSelected")
                .historyDeleteConfirmation(isPresented: $confirmsDelete, perform: deleteChosen)
            }
        }
        .appControlSize(.large)
        .padding(.horizontal, Layout.gutter).padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
    }
    #endif

    #if os(tvOS)
    @ViewBuilder private var actions: some View {
            let all = !entries.isEmpty && selected.isSuperset(of: entries.map(\.id))
            if managing {
                Button(L10n.text(all ? "Deselect All" : "Select all")) { selected = all ? [] : Set(entries.map(\.id)) }
                    .controlButton().accessibilityIdentifier("history.selectAll")
                Button { deletionIDs = selected; deletionSince = nil; confirmsDelete = true } label: {
                    Label(L10n.text("Delete selected (%lld)", selected.count), systemImage: "trash").lineLimit(1).fixedSize()
                }
                .controlButton().disabled(selected.isEmpty).accessibilityIdentifier("history.deleteSelected")
                Button(L10n.text("Done")) { managing = false; selected.removeAll() }
                    .controlButton(prominent: true).accessibilityIdentifier("history.manage")
            } else {
                HistorySourceFilterMenu().controlButton()
                Button { managing = true } label: {
                    Label(L10n.text("Manage history"), systemImage: "checklist").lineLimit(1).fixedSize()
                }
                .controlButton().accessibilityIdentifier("history.manage")
                Button { deletionIDs = Set(visibleEntries.map(\.id)); deletionSince = nil; confirmsDelete = true } label: {
                    Label(L10n.text("Clear history"), systemImage: "trash").lineLimit(1).fixedSize()
                }
                .controlButton()
                // The spans of the More menu off Apple TV (#5653).
                Menu {
                    recentClearButtons
                } label: {
                    Label(L10n.text("Clear Recent History"), systemImage: "clock.arrow.circlepath").lineLimit(1).fixedSize()
                }
                .controlButton()
                .disabled(recentEntries(within: HistoryClearSpan.day.seconds).isEmpty)
            }
    }
    #endif

    /// Clear the titles watched in the last hour, three hours, half a day or a day (#5653), each only while
    /// something was watched in it. They go through the same confirmation as Clear history.
    @ViewBuilder private var recentClearButtons: some View {
        ForEach(HistoryClearSpan.allCases) { span in
            let ids = Set(recentEntries(within: span.seconds).map(\.id))
            Button(role: .destructive) {
                deletionIDs = ids; deletionSince = Date().addingTimeInterval(-span.seconds); confirmsDelete = true
            } label: {
                Label(L10n.text(span.title), menuIcon: "clock.arrow.circlepath")
            }
            .disabled(ids.isEmpty)
        }
    }

    /// The visible titles whose newest record is within the last given number of seconds.
    private func recentEntries(within seconds: TimeInterval) -> [PlaybackHistoryEntry] {
        let since = Date().addingTimeInterval(-seconds)
        return visibleEntries.filter { $0.updatedAt >= since }
    }

    /// Selects or deselects while managing; otherwise the card resumes the title itself.
    private func tap(_ entry: PlaybackHistoryEntry) {
        #if os(iOS)
        if Date().timeIntervalSince(lastSwipe) < 0.3 { return }
        #endif
        if selected.contains(entry.id) { selected.remove(entry.id) } else { selected.insert(entry.id) }
    }
}

#if os(iOS)
struct SelectionFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}
#endif

/// The spans of history that can be cleared at once: what was watched in the last hour, three hours,
/// half a day or a day (#5653).
enum HistoryClearSpan: CaseIterable, Identifiable {
    case hour, threeHours, halfDay, day
    var id: Self { self }
    var seconds: TimeInterval {
        switch self {
        case .hour: 3600
        case .threeHours: 3 * 3600
        case .halfDay: 12 * 3600
        case .day: 24 * 3600
        }
    }
    var title: String {
        switch self {
        case .hour: "Clear the Last Hour"
        case .threeHours: "Clear the Last 3 Hours"
        case .halfDay: "Clear the Last 12 Hours"
        case .day: "Clear the Last Day"
        }
    }
}

enum HistoryMetrics {
    /// Continue Watching card width on Watch Now; the History page lets the grid size its cards.
    #if os(tvOS)
    static let card: CGFloat = DiscoverLayout.posterWidth
    #elseif os(macOS)
    static let card: CGFloat = 150
    #else
    static let card: CGFloat = 120
    #endif
    /// Continue Watching on Watch Now: 16:9 cards twice as wide. The History page keeps portrait covers.
    static let landscapeCard = card * 2
    static let landscapeShape: CGFloat = 16.0 / 9.0
}

enum HistoryFormat {
    static var leaveContinueWatching: String { L10n.text("Remove from Continue Watching") }

    static func status(_ entry: PlaybackHistoryEntry) -> String {
        entry.isWatched ? L10n.text("Watched")
            : entry.completed ? L10n.text("Finished · Watch again") : L10n.text("Continue from %@", EpisodeSkipSettings.formatTime(entry.position))
    }

    /// The History page's line: how much of the episode was watched and how long it is, "16:18 / 46:00", and how
    /// many episodes the line has when history kept it, "· 共 40 集" (#4391); the status when it is finished or
    /// its length isn't known.
    static func watched(_ entry: PlaybackHistoryEntry) -> String {
        guard !entry.isWatched, !entry.completed, entry.duration > 0 else { return status(entry) }
        let times = EpisodeSkipSettings.formatTime(entry.position) + " / " + EpisodeSkipSettings.formatTime(entry.duration)
        guard let total = entry.context.episodeTotal, total > 1 else { return times }
        return times + " · " + L10n.text("%@ Episodes", String(total))
    }
}

/// A watched title as a poster card, with progress along the poster's foot. Continue Watching shows
/// the episode; the History page (`details`) adds the source and where playback resumes.
#if os(iOS)
/// The swipe that selects titles, on the History page and the bookshelf (#10742). From iOS 18 a SwiftUI drag anywhere in a scroll view's content holds the scroll
/// back even when it means to leave it alone, so the page being managed could not be scrolled at all (#10254). There a
/// UIKit pan takes sideways drags only: an up or down one never begins it, and scrolls. iOS 17 keeps the SwiftUI drag.
struct SwipeSelectionGesture<Fallback: Gesture>: ViewModifier {
    let active: Bool
    let space: String
    let fallback: Fallback
    let changed: (CGPoint, CGPoint) -> Void
    let ended: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(SidewaysPan(active: active, space: space, changed: changed, ended: ended))
        } else {
            content.simultaneousGesture(fallback, including: active ? .all : .subviews)
        }
    }
}

@available(iOS 18, *)
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    let active: Bool
    let space: String
    let changed: (CGPoint, CGPoint) -> Void
    let ended: () -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start: CGPoint?
        var undecided: DispatchWorkItem?
        /// The scroll waits for this pan to fail before it may begin, so a slow or diagonal start held the
        /// page still and the scroll never answered (#10509). A touch that has not clearly gone sideways
        /// within a short window fails this pan instead, which releases the scroll for that touch; a fast
        /// sideways swipe begins well inside the window and still selects.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            undecided?.cancel()
            let work = DispatchWorkItem { [weak recognizer] in
                guard let recognizer, recognizer.state == .possible, recognizer.isEnabled else { return }
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
            undecided = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
            return true
        }
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            undecided?.cancel(); undecided = nil
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let moved = pan.translation(in: pan.view)
            // Clearly sideways, not merely more sideways than down: a diagonal start is a scroll that
            // drifted, and taking it for a selection left the page unmoved.
            return abs(moved.x) > abs(moved.y) * 1.4
        }
        /// The page's scroll waits for this one to tell the direction, which it does as soon as the finger moves.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = active
        return pan
    }
    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        if pan.isEnabled != active { pan.isEnabled = active }
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let point = context.converter.location(in: .named(space))
        switch pan.state {
        case .began:
            context.coordinator.undecided?.cancel(); context.coordinator.undecided = nil
            // Where the finger went down, before it had moved far enough to tell its direction.
            let moved = context.converter.translation(in: .named(space)) ?? .zero
            let start = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
            context.coordinator.start = start
            changed(start, point)
        case .changed:
            if let start = context.coordinator.start { changed(start, point) }
        case .ended, .cancelled, .failed:
            context.coordinator.start = nil
            ended()
        default: break
        }
    }
}
#endif

struct HistoryCard: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    @Environment(\.openHistoryDetails) private var openDetails
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    let entry: PlaybackHistoryEntry
    /// Whether the card is selected while managing history; nil outside managing.
    var selection: Bool? = nil
    var details = false
    var removesFolded = true
    var posterAspectRatio: CGFloat = 2.0 / 3.0
    var cardWidth: CGFloat = HistoryMetrics.card
    /// Replaces resuming, for managing.
    var action: (() -> Void)? = nil
    @State private var hovering = false
    /// The TMDB work a Cloud Files folder's history entry found (#2894): its context carries no poster and the raw
    /// folder name, while the file list and poster wall look the title up through CloudPosters.
    @State private var cloudWork: CloudPosters.Work?
    /// The same show's line from a source that gave a cover, when TMDB has none for the folder (#11908).
    @State private var coverLine: PlaybackHistoryContext?
    /// A landscape card's TMDB backdrop, when this device already matched the title (never a new search).
    @State private var backdrop: URL?
    /// The library's cover for the title, used when the source's poster is missing or won't load (#5042).
    @State private var libraryPoster: URL?
    /// The source poster was there and failed to load: the library cover takes its place.
    @State private var sourcePosterFailed = false
    private var landscape: Bool { posterAspectRatio > 1 }
    /// The source's poster: its own, or a Cloud Files folder's found work poster.
    private var sourcePoster: URL? { entry.context.poster ?? cloudWork?.poster ?? coverLine?.poster }
    private var sourcePosterHeaders: [String: String] {
        (entry.context.poster == nil && cloudWork?.poster == nil ? coverLine : entry.context)?.posterHeaders ?? [:]
    }
    /// What the cover shows: the source poster while it works, else the library's cover (#5042).
    private var shownPoster: URL? {
        if let sourcePoster, !sourcePosterFailed { return sourcePoster }
        return libraryPoster
    }
    @AppStorage(HistoryFileDetails.key) private var showsFileDetails = false
    #if !os(tvOS)
    @State private var changingSource = false
    #endif
    /// Touch has no hover, so the empty heart stays available there. The remote cannot press a heart on a card (the
    /// card's menu has Like), so Apple TV shows only a saved one.
    private var heartRevealed: Bool {
        #if os(macOS)
        hovering
        #elseif os(tvOS)
        false
        #else
        true
        #endif
    }
    /// Touch has no hover either, so the ⓘ that opens the title's page instead of resuming stays
    /// available there (#11002); only a pointer reveals it on Mac, and the remote uses the menu.
    private var detailsRevealed: Bool {
        #if os(macOS)
        hovering
        #elseif os(tvOS)
        false
        #else
        true
        #endif
    }
    var body: some View {
        // The heart is a sibling of the poster button, so a click does not resume or change the selection.
        ZStack(alignment: .topLeading) {
            posterButton
            FavoriteHeartButton(item: entry.favoriteItem(), name: entry.context.videoName, onArtwork: true, revealed: heartRevealed)
                .fixedSize()
                .padding(8)
                .allowsHitTesting(drag?.active != true)
        }
        #if !os(tvOS)
        // The menu lifts the whole card. Lifted from the poster alone, it left the heart drawn above
        // the poster behind: alone over the hole for a moment, then gone under the blur, a flicker.
        .contextMenu { menu }
        #endif
        .overlay(alignment: .topTrailing) {
            if selection == nil, hovering || detailsRevealed {
                HStack(spacing: 6) {
                    if detailsRevealed, let details = detailsRoute { detailsButton(details) }
                    // Removing stays pointer-only, so a stray touch cannot delete the entry.
                    if hovering { historyRemove }
                }
                    .padding(8)
                    .transition(.opacity)
            }
        }
        #if !os(tvOS)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        #endif
        // Only cards on screen ask; one scrolled away before its turn gives the turn up.
        .task(id: entry.id) {
            if landscape { await lookUpBackdrop() }
            await lookUpCloudPoster()
            // No source poster at all: the library's cover stands in straight away (#5042).
            if sourcePoster == nil { await lookUpLibraryPoster() }
        }
        // The source poster was there but failed to load: fall back to the library's cover (#5042).
        .task(id: sourcePosterFailed) {
            guard sourcePosterFailed else { return }
            await lookUpLibraryPoster()
        }
        #if !os(tvOS)
        .sheet(isPresented: $changingSource) {
            DetailSourcesSheet(name: entry.context.videoName, year: entry.context.year, site: entry.context.sourceKey) { match in
                changingSource = false
                store.switchHistorySource(entry, to: match)
            } searchAll: {
                changingSource = false
                store.searchVideos(entry.context.videoName)
            }
        }
        #endif
    }

    /// A Cloud Files folder's history entry carries no poster and the raw folder name (#2894), so its card looks the
    /// title up the same way the file list and poster wall do. Other entries already carry a poster and skip this.
    private func lookUpCloudPoster() async {
        guard entry.context.poster == nil, entry.context.sourceKey == CloudFiles.sourceKey else { return }
        let name = MediaName(entry.context.videoName, isFile: false)
        guard name.isTitle else { return }
        if let found = await CloudPosters.shared.work(for: name), !Task.isCancelled { cloudWork = found }
        if cloudWork?.poster == nil, !Task.isCancelled { coverLine = PlaybackHistory.coverLine(for: entry.context, in: store.visibleHistory) }
    }

    /// Landscape cards show the title's TMDB backdrop when its page already matched it, as Up Next does; otherwise the
    /// title's own cover, which stands whole over a blur of itself when it is portrait (`PosterImage.shape`).
    private func lookUpBackdrop() async {
        guard backdrop == nil, let found = await WatchNowHeroState.knownDetails(entry.context)?.backdrop, !Task.isCancelled else { return }
        backdrop = found
    }

    /// The library's cover for a title whose source poster is missing or failed to load (#5042): the artwork of the
    /// TMDB work the title's page already matched or kept, as Watch Now's backdrop does, never a new search.
    private func lookUpLibraryPoster() async {
        guard libraryPoster == nil, !Task.isCancelled else { return }
        guard let found = await WatchNowHeroState.knownDetails(entry.context), !Task.isCancelled else { return }
        libraryPoster = found.poster ?? found.heroPoster ?? found.backdrop
    }

    /// Takes the card out of the list it is in: on the history page the record goes, on Watch Now the title only leaves
    /// Continue Watching (#10676). A pointer shows it; the context menu stays for touch and the remote.
    private var historyRemove: some View {
        ArtworkBadgeButton(symbol: "xmark", label: details ? L10n.text("Remove from history") : HistoryFormat.leaveContinueWatching, destructive: details) {
            guard drag?.active != true else { return }
            if details { withAnimation(ContinuousMotion.rows) { store.removeHistory([entry.id], folded: removesFolded) } }
            else { store.leaveContinueWatching(entry) }
        }
        .allowsHitTesting(drag?.active != true)
    }

    /// Opens the title's page, with its episodes, instead of resuming it. Touch keeps it shown; a pointer
    /// reveals it on Mac, and the context menu has it too.
    private func detailsButton(_ route: Route) -> some View {
        ArtworkBadgeButton(symbol: "info", label: L10n.text("Show Details")) {
            guard drag?.active != true else { return }
            openDetails?(route)
        }
        .allowsHitTesting(drag?.active != true)
    }

    /// Unlike tapping a card to resume, Show Details opens the page without starting playback.
    private var detailsRoute: Route? {
        guard action == nil, openDetails != nil else { return nil }
        return store.historyDetailsRoute(entry)
    }

    private var posterButton: some View {
        Group {
            #if os(iOS)
            // On an iPhone the title's watch page opens and resumes it at the top (`VideoDetailView`).
            // A listening source's episode resumes in the music player instead, with no page under it (#3407).
            if action == nil, WatchPage.applies(horizontalSizeClass, verticalSizeClass), let client = store.historyClient(entry),
               !store.resumesInMusicPlayer(entry, client: client) {
                RouteLink { VideoDetailView(video: entry.listVideo, client: client, resume: entry) } label: { cardLabel }
                    .cardButton()
            } else {
                resumeButton
            }
            #else
            resumeButton
            #endif
        }
        .accessibilityAddTraits(selection == true ? [.isSelected] : [])
        .accessibilityIdentifier((selection != nil ? "history.select." : "history.resume.") + entry.context.videoID)
        #if os(tvOS)
        // The remote opens a menu on the focused button, so it stays here.
        .contextMenu { menu }
        #endif
    }

    private var resumeButton: some View {
        Button {
            guard drag?.active != true else { return }
            if let action { action() } else { store.resume(entry) }
        } label: { cardLabel }
        .cardButton()
    }

    /// The short episode label when history kept a netdisk file's name (#521, #522): the card cut a long name off after
    /// the show's, so every episode of a series looked the same. With file details on, its size and quality follow
    /// the number (#595).
    private var episodeLabel: String {
        EpisodeLabels.historyLabel(entry.context.episodeName, showsDetails: showsFileDetails)
    }

    private var cardLabel: some View {
        VStack(alignment: centredCaptions ? .center : .leading, spacing: 8) {
            Color.clear.aspectRatio(posterAspectRatio, contentMode: .fit)
                .overlay {
                    if let backdrop {
                        PosterImage(url: backdrop)
                    } else {
                        // The source poster's own headers only apply while it is the one shown; the library cover
                        // needs none. A failed source poster reports back so the library cover replaces it (#5042).
                        let usingSource = sourcePoster != nil && !sourcePosterFailed
                        PosterImage(url: usingSource ? sourcePoster : libraryPoster,
                                    headers: usingSource ? sourcePosterHeaders : [:],
                                    shape: landscape ? posterAspectRatio : nil,
                                    onFailure: usingSource ? { sourcePosterFailed = true } : nil)
                    }
                }
                #if os(tvOS)
                .coverOverlay(alignment: .bottom) {
                    if entry.duration > 0 {
                        // White on the artwork, as in the TV app: the accent is near-black in light mode.
                        GeometryReader { proxy in
                            Capsule().fill(.white.opacity(0.25))
                                .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: proxy.size.width * entry.progress) }
                        }
                        .frame(height: 5).padding(10)
                    }
                }
                #else
                // A ring and the percentage in the corner, smaller than a bar across the cover's foot.
                .coverOverlay(alignment: .bottomTrailing) {
                    if entry.duration > 0 {
                        HistoryProgressBadge(progress: entry.progress, finished: entry.completed).padding(8)
                    }
                }
                #endif
                .coverOverlay(alignment: .topTrailing) {
                    if let selection {
                        Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                            .font(.title2).symbolRenderingMode(.palette)
                            .foregroundStyle(selection ? Brand.onAccent : .white, selection ? Brand.accent : .black.opacity(0.35))
                            .contentTransition(.symbolEffect(.replace))
                            .padding(8)
                    }
                }
                .coverOverlay(animated: true) {
                    // Preparing this title; choosing another card switches to that one.
                    if store.resumingHistoryID == entry.id {
                        ZStack {
                            Color.black.opacity(0.5)
                            ProgressView().appControlSize(.large).tint(.white)
                        }
                    }
                }
                #if os(macOS)
                // A play button in the middle under the pointer (#3688): a click on the card already resumes, but
                // nothing on it said so. Drawn in the card's own button, so a click on it resumes as the card does;
                // not while managing, nor over the spinner of a title being prepared.
                .overlay {
                    if hovering, selection == nil, action == nil, store.resumingHistoryID != entry.id {
                        Image(systemName: "play.fill").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                            .offset(x: 1.5)
                            .frame(width: 52, height: 52)
                            .background(Circle().fill(.black.opacity(0.55)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }
                }
                #endif
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(selection == false ? 0.6 : 1)
                .zoomCover(cornerRadius: 10)
            Text(cloudWork?.name ?? entry.context.displayVideoName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                .cardCaption()
            // Two texts, so each keeps its share of the line (#9927): joined in one, a long episode name cut the source
            // off, and Continue Watching showed no source at all.
            HStack(spacing: 4) {
                Text(episodeLabel).lineLimit(1)
                if !entry.context.sourceName.isEmpty {
                    Text("·").fixedSize()
                    Text(SourceLabel(entry.context.sourceName).text).lineLimit(1)
                }
            }
            .font(.caption).foregroundStyle(.secondary).cardCaption()
            if details {
                Text(HistoryFormat.watched(entry)).font(.caption).monospacedDigit().foregroundStyle(.tertiary).lineLimit(1)
                    .cardCaption()
                    .accessibilityLabel(HistoryFormat.status(entry))
            }
        }
        .frame(width: details ? nil : cardWidth)
        .frame(maxWidth: details ? .infinity : nil, alignment: .leading)
    }

    /// On Apple TV's Watch Now the captions are centred under the cover, as Discover's.
    private var centredCaptions: Bool {
        #if os(tvOS)
        !details
        #else
        false
        #endif
    }

    @ViewBuilder private var menu: some View {
        if let details = detailsRoute {
            Button(L10n.text("Show Details"), menuIcon: "info.circle") { openDetails?(details) }
        }
        #if !os(tvOS)
        if store.subscription != nil, !entry.context.videoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button(L10n.text("Change Source"), menuIcon: "arrow.left.arrow.right") { changingSource = true }
        }
        #endif
        FavoriteMenuButton(item: entry.favoriteItem(), name: entry.context.videoName)
        WatchedMenuButtons(context: entry.context, wholeTitle: true)
        if details {
            Button(L10n.text("Remove from history"), menuIcon: "trash", role: .destructive) { withAnimation(ContinuousMotion.rows) { store.removeHistory([entry.id], folded: removesFolded) } }
        } else {
            Button(HistoryFormat.leaveContinueWatching, menuIcon: "minus.circle") { store.leaveContinueWatching(entry) }
        }
    }
}

/// Mark as Watched and Mark as Unwatched in a title's or an episode's menu (#3833), as Infuse has them. History keeps
/// one entry per title: the episode watched last and where it stopped. A title marked watched leaves Continue Watching
/// until it is played again; an episode marked watched is finished, so the title's page and Continue Watching go on
/// with the next one, as after playing it through, and its line's last episode marks the whole title. Unwatched
/// forgets where the title stopped. Both change the history as playing does, so they sync as it does. Incognito
/// remembers nothing, so it has neither.
struct WatchedMenuButtons: View {
    @Environment(Store.self) private var store
    let context: PlaybackHistoryContext
    /// The whole title (a Continue Watching or History card) rather than one of its episodes.
    var wholeTitle = false
    /// For an episode: it is the last on its line, so watching it finishes the title.
    var lastEpisode = false
    var body: some View {
        if Incognito.remembers(playing: context) {
            let entry = store.playbackHistory.entries.first { $0.id == context.id }
            let here = entry.map { $0.context.episodeID == context.episodeID && $0.context.episodeFlag == context.episodeFlag } ?? false
            let watched = wholeTitle ? entry?.isWatched == true : here && entry?.completed == true
            if !watched {
                Button(L10n.text("Mark as Watched"), menuIcon: "checkmark.circle") {
                    store.playbackHistory.markWatched(context, title: wholeTitle || lastEpisode)
                }
            }
            if let entry, wholeTitle || here {
                Button(L10n.text("Mark as Unwatched"), menuIcon: "circle") { store.playbackHistory.markUnwatched(entry.id) }
            }
        }
    }
}

extension View {
    /// Asks before removing history. Off Apple TV it hangs on the button that asked (the selection bar's Delete or
    /// the bar's More menu, never both on screen): an iPad shows it as a popover pointing at its source, and hung on
    /// the whole page it pointed at the top edge, under the tab bar, its title cut off and its message gone (#3446).
    /// Shared with Watch Now's Clear history button (#3520), so the same confirmation guards both places.
    func historyDeleteConfirmation(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        confirmationDialog(L10n.text("Remove selected history and its cached content?"), isPresented: isPresented, titleVisibility: .visible) {
            Button(L10n.text("Remove from history"), role: .destructive, action: perform)
                .accessibilityIdentifier("history.confirmDelete")
        } message: {
            Text(L10n.text("Removing a title also clears its cached content and skip times."))
        }
    }
}

extension Store {
    /// The explicit Show Details action is distinct from Resume, even with Play Automatically enabled (#6409).
    func historyDetailsRoute(_ entry: PlaybackHistoryEntry) -> Route? {
        guard let client = historyClient(entry) else { return nil }
        let video = entry.listVideo
        return Route { AnyView(VideoDetailView(video: video, client: client, allowsAutomaticPlayback: false)) }
    }
}

extension EnvironmentValues { @Entry var openHistoryDetails: ((Route) -> Void)? = nil }

extension View {
    /// Lets the history cards under it open a title's page (`HistoryCard.detailsRoute`). Outside the cards' lazy grids:
    /// a navigation destination inside a lazy container is not supported.
    func historyDetailsDestination() -> some View { modifier(HistoryDetailsDestination()) }
}

private struct HistoryDetailsDestination: ViewModifier {
    @Environment(\.openRoute) private var openRoute
    @State private var route: Route?
    func body(content: Content) -> some View {
        content
            .environment(\.openHistoryDetails) { if let openRoute { openRoute($0) } else { route = $0 } }
            .navigationDestination(item: $route) { route in
                #if os(macOS)
                route.build().musicBar().environment(\.swapRoute, nil)
                #else
                route.build().environment(\.swapRoute, nil)
                #endif
            }
    }
}

#if !os(tvOS)
/// How far a title got, in its cover's corner: a ring and the percentage on a dark plate; to the end, a checkmark.
struct HistoryProgressBadge: View {
    let progress: Double
    var finished = false
    var body: some View {
        let value = min(max(progress, 0), 1)
        HStack(spacing: 4) {
            if finished {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
            } else {
                ZStack {
                    Circle().stroke(.white.opacity(0.3), lineWidth: 2)
                    Circle().trim(from: 0, to: max(value, 0.03))
                        .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)
                Text(value.formatted(.percent.precision(.fractionLength(0))))
            }
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, finished ? 5 : 6).frame(minWidth: 20, minHeight: 20)
        .background(Capsule().fill(.black.opacity(0.55)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(finished ? L10n.text("Watched") : value.formatted(.percent.precision(.fractionLength(0))))
    }
}
#endif

/// The sources the history holds, each ticked while its titles show and dimmed when the viewer hid only its history
/// (#4497, #8288). The titles stay saved either way; showing the source brings them back. Sources the viewer hid
/// altogether (`HiddenSources`) are not listed here: they are shown again on the Sources page.
struct HistorySourceFilterMenu: View {
    @Environment(Store.self) private var store
    #if !os(tvOS)
    /// The source the page is narrowed to (#10816).
    @Binding var picked: String?
    #endif
    private var history: PlaybackHistory { store.playbackHistory }

    private struct Source: Identifiable {
        let id: String
        let name: String
        let context: PlaybackHistoryContext
    }

    /// One row per source the history holds, in the order their newest title was watched.
    private var sources: [Source] {
        var seen = Set<String>()
        var list: [Source] = []
        for entry in history.entries where !store.hiddenSources.contains(entry.context) {
            let context = entry.context
            let id = context.sourceKey == CloudFiles.sourceKey
                ? context.episodeFlag : context.origin.absoluteString + "|" + context.sourceKey
            guard seen.insert(id).inserted else { continue }
            list.append(Source(id: id, name: context.sourceName.isEmpty ? context.sourceKey : context.sourceName, context: context))
        }
        return list
    }

    var body: some View {
        if !sources.isEmpty {
            Menu {
                #if !os(tvOS)
                let choices = HistorySourcePick.sources(store.unmergedHistory)
                if choices.count > 1 {
                    Picker(L10n.text("From Source"), menuIcon: "line.3.horizontal.decrease", selection: $picked) {
                        Text(L10n.text("All Sources")).tag(String?.none)
                        ForEach(choices) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("history.pickSource")
                    Divider()
                }
                #endif
                // One line for a show watched on several sources (#5069, #6972); off lists each source's line.
                if sources.count > 1 {
                    Toggle(L10n.text("Merge the Same Title from Other Sources"), menuIcon: "square.stack",
                           isOn: Binding { store.mergesHistorySources } set: { store.mergesHistorySources = $0 })
                        .accessibilityIdentifier("history.mergeSources")
                    Divider()
                }
                ForEach(sources) { source in
                    let hidden = store.hiddenHistorySources.contains(source.context)
                    Button { store.hiddenHistorySources.toggle(source.context) } label: {
                        Label(source.name, menuIcon: hidden ? "eye.slash" : "checkmark")
                    }
                    .accessibilityIdentifier("history.source." + SourceLists.accessibilityID(source.id))
                }
            } label: {
                Label(L10n.text("Sources in History"), toolbarIcon: "line.3.horizontal.decrease").lineLimit(1)
            }
            .accessibilityIdentifier("history.sources")
        }
    }
}

/// Which playback history entries the page shows: all, videos, music, or audiobooks (#6933, #3059).
private enum HistoryKind: String, CaseIterable, Identifiable {
    case all, videos, music, audiobooks
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: L10n.text("All")
        case .videos: L10n.text("Videos")
        case .music: L10n.text("Music")
        case .audiobooks: L10n.text("Audiobooks")
        }
    }

    /// Music is what resumes in the music player, as the history card decides it (#3407), but a
    /// book being listened to is its own kind (#3059): it used to sit under Music, or under
    /// Videos when its source's name said nothing about sound. An entry whose source is gone is
    /// judged by the source's name.
    @MainActor func keeps(_ entry: PlaybackHistoryEntry, store: Store) -> Bool {
        switch self {
        case .all: return true
        case .videos: return !Self.isMusic(entry, store: store) && !Self.isAudiobook(entry, store: store)
        case .music: return Self.isMusic(entry, store: store) && !Self.isAudiobook(entry, store: store)
        case .audiobooks: return Self.isAudiobook(entry, store: store)
        }
    }

    /// A Legado audiobook chapter, or a listening source whose name or spider class says book
    /// rather than song.
    @MainActor private static func isAudiobook(_ entry: PlaybackHistoryEntry, store: Store) -> Bool {
        if NovelListening.isAudiobook(entry.context) { return true }
        guard isMusic(entry, store: store) else { return false }
        let name = entry.context.sourceName
        let api = store.historyClient(entry)?.site.api.lowercased() ?? ""
        return ["听书", "有声", "评书", "相声"].contains { name.contains($0) }
            || ["tingshu", "audiobook"].contains { api.contains($0) }
    }

    @MainActor private static func isMusic(_ entry: PlaybackHistoryEntry, store: Store) -> Bool {
        if let client = store.historyClient(entry) { return store.resumesInMusicPlayer(entry, client: client) }
        return AudioSources.isCandidate(name: entry.context.sourceName, api: "")
    }
}
