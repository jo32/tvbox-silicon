import SwiftUI
import TVCore
import UniformTypeIdentifiers
#if !os(macOS)
import UIKit
#endif
#if os(iOS)
import BackgroundTasks
#endif

/// Downloaded episodes, the download queue, and how much space they take.
struct DownloadsView: View {
    @Environment(Store.self) private var store
    @State private var action: CachedShowAction?
    /// Videos or songs, once there are songs; videos first unless only songs are saved.
    @State private var kind = Kind.videos
    /// How the downloaded shows are listed, and 倒序 (#653): the other way round.
    @StoredSetting("downloads.sort") private var sort = DownloadSort.date
    @StoredSetting("downloads.reversed") private var reversed = false
    #if !os(tvOS)
    /// Wide cards, or posters in the sizes of Discover's See All pages (#9773).
    @StoredSetting(DownloadGridSize.key) private var gridSize = DownloadGridSize.wide
    #endif
    /// The cached shows picked to delete (#6281, #6401); nil while not selecting.
    @State private var selection: Set<String>?
    private var library: DownloadLibrary { .shared }
    enum Kind: Hashable { case videos, music, comics }

    var body: some View {
        Group {
            if hasMusic && kind == .music {
                MusicDownloadsView(embedded: true)
            } else if hasComics && kind == .comics {
                #if !os(tvOS)
                ComicDownloadsView(embedded: true)
                #endif
            } else if library.isEmpty {
                // One message instead of an empty storage card above it: a 0 KB total says nothing new.
                EmptyDownloads(available: library.usage.available) { store.section = .sites }
            } else {
                content
            }
        }
        .modifier(DownloadKindBar(music: hasMusic, comics: hasComics, kind: $kind))
        .onAppear { if library.isEmpty { kind = hasMusic ? .music : hasComics ? .comics : .videos } }
        .screenBackdrop()
        .tabTitle(L10n.text("Offline Cache"))
        .task { await library.measure() }
        .onChange(of: library.completedItems.count) { Task { await library.measure() } }
        #if os(macOS)
        // Space in one line under the window title, as Finder's status bar has it: beside a whole disk the
        // downloads were a sliver on a bar that was nearly all "Other".
        .navigationSubtitle(library.isEmpty || (hasMusic && kind == .music) || (hasComics && kind == .comics) ? "" : storageSummary)
        // Files may have been deleted or moved in Finder while the app was in the background.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await library.measure() }
        }
        #endif
        .cachedShowAction($action)
        #if !os(tvOS)
        // Select, as Playback History's Manage: the shows get checkmarks and a glass bar floats over the page.
        .toolbar {
            if kind == .videos, !library.completedItems.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    if selection == nil {
                        Button(L10n.text("Select"), systemImage: "checkmark.circle") { selection = [] }
                            .accessibilityIdentifier("downloads.select")
                    } else {
                        Button(L10n.text("Done")) { selection = nil }.accessibilityIdentifier("downloads.select")
                    }
                }
                if selection == nil {
                    ToolbarItem(placement: .primaryAction) { DownloadGridSizeMenu(size: $gridSize) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selection != nil, kind == .videos {
                DownloadShowsDeleteBar(selection: $selection).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: selection == nil)
        .onChange(of: library.completedItems.isEmpty) { _, empty in if empty { selection = nil } }
        .onChange(of: kind) { _, _ in selection = nil }
        #if DEBUG
        // `-qaSelectDownloads 1` opens the page selecting, with the first show picked.
        .onAppear {
            if UserDefaults.standard.bool(forKey: "qaSelectDownloads") {
                selection = Set(DownloadShow.group(library.completedItems, by: sort, reversed: reversed).prefix(1).map(\.id))
            }
        }
        #endif
        #endif
    }

    /// Songs are saved apart, in Music; this page leads there too.
    private var hasMusic: Bool { !MusicDownloadLibrary.shared.items.isEmpty }
    /// Comic chapters cached to read offline (#3700); none on Apple TV.
    private var hasComics: Bool {
        #if os(tvOS)
        false
        #else
        !ComicDownloadLibrary.shared.items.isEmpty
        #endif
    }

    #if os(macOS)
    private var storageSummary: String {
        let used = L10n.text("%@ used by the cache", DownloadFormat.size(library.usage.downloads + MusicDownloadLibrary.shared.size + ComicDownloadLibrary.shared.size))
        guard let free = library.usage.available else { return used }
        return used + " · " + L10n.text("%@ free", DownloadFormat.size(free))
    }
    #endif

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                #if !os(macOS)
                DownloadStorageSection()
                #endif
                DownloadQueueSection()
                #if os(tvOS)
                DownloadedShowsSection(sort: $sort, reversed: $reversed, action: $action, selection: $selection)
                #else
                DownloadedShowsSection(sort: $sort, reversed: $reversed, action: $action, selection: $selection, gridSize: $gridSize)
                #endif
            }.pageContainer()
        }
    }
}

#if !os(macOS)
private struct DownloadStorageSection: View {
    private var library: DownloadLibrary { .shared }
    /// Cached comic chapters, which Apple TV doesn't keep.
    @MainActor static var comics: Int64 {
        #if os(tvOS)
        0
        #else
        ComicDownloadLibrary.shared.size
        #endif
    }
    var body: some View {
        StorageCard(usage: library.usage, songs: MusicDownloadLibrary.shared.size + DownloadStorageSection.comics)
    }
}
#endif

/// The active/queued downloads section, isolated so 1-second progress ticks don't invalidate the cached shows grid.
private struct DownloadQueueSection: View {
    private var library: DownloadLibrary { .shared }
    /// Folded to one line (#1693): a long queue pushed what is already cached below the screen.
    @StoredSetting("downloads.queueFolded") private var folded = false
    /// Cancel All asks once: the parts of a cancelled episode already fetched are thrown away with it, and a queue
    /// of a whole season is easy to reach for by mistake (#5878).
    @State private var confirmsCancelAll = false

    var body: some View {
        let pending = library.pendingItems
        if !pending.isEmpty {
            queue(pending)
        }
    }

    #if os(macOS)
    /// The queue as Safari's downloads list: one grouped box of rows, with quiet text controls above it.
    private func queue(_ pending: [DownloadItem]) -> some View {
        let allPaused = pending.allSatisfy { $0.status == .paused || $0.status == .failed }
        let positions = Self.queuePositions(in: pending)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                foldButton(count: pending.count)
                Spacer(minLength: 12)
                Menu {
                    Picker(L10n.text("At a Time"), selection: Binding(get: { library.simultaneous }, set: { library.simultaneous = $0 })) {
                        ForEach(1...4, id: \.self) { Text(L10n.text("%lld at a time", $0)).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: {
                    Text(L10n.text("%lld at a time", library.simultaneous))
                }
                .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                Divider().frame(height: 12)
                if allPaused {
                    Button(L10n.text("Resume All")) { library.resumeAll() }.buttonStyle(.borderless)
                } else {
                    Button(L10n.text("Pause All")) { library.pauseAll() }.buttonStyle(.borderless)
                }
                Divider().frame(height: 12)
                // #5878: a queue of a season's episodes came off one row at a time.
                Button(L10n.text("Cancel All"), role: .destructive) { confirmsCancelAll = true }.buttonStyle(.borderless)
            }
            .font(.subheadline)
            .padding(.horizontal, 4)
            if folded {
                foldedSummary(pending)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(pending.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().padding(.leading, 70) }
                        QueueRow(item: item, rate: library.rates[item.id], position: positions[item.id])
                    }
                }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)) }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .confirmationDialog(L10n.text("Cancel all %lld cached items?", pending.count), isPresented: $confirmsCancelAll,
                            titleVisibility: .visible) {
            Button(L10n.text("Cancel All"), role: .destructive) { library.remove(pending.map(\.id)) }
        }
    }
    #else
    private func queue(_ pending: [DownloadItem]) -> some View {
        let allPaused = pending.allSatisfy { $0.status == .paused || $0.status == .failed }
        let positions = Self.queuePositions(in: pending)
        return VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            HStack(alignment: .center, spacing: 12) {
                #if os(tvOS)
                SectionHeader(title: L10n.text("Caching")).fixedSize().layoutPriority(1)
                Text("\(pending.count)").font(.headline).monospacedDigit().foregroundStyle(.secondary)
                #else
                foldButton(count: pending.count)
                #endif
                Spacer(minLength: 12)
                Menu {
                    Picker(L10n.text("At a Time"), selection: Binding(get: { library.simultaneous }, set: { library.simultaneous = $0 })) {
                        ForEach(1...4, id: \.self) { Text(L10n.text("%lld at a time", $0)).tag($0) }
                    }
                } label: {
                    FittingLabel(title: L10n.text("%lld at a time", library.simultaneous), symbol: "square.stack.3d.down.right")
                }
                .controlButton()
                if allPaused {
                    Button { library.resumeAll() } label: { FittingLabel(title: L10n.text("Resume All"), symbol: "play.fill") }.controlButton()
                } else {
                    Button { library.pauseAll() } label: { FittingLabel(title: L10n.text("Pause All"), symbol: "pause.fill") }.controlButton()
                }
                // #5878: a queue of a season's episodes came off one row at a time.
                Button { confirmsCancelAll = true } label: { FittingLabel(title: L10n.text("Cancel All"), symbol: "xmark") }
                    .controlButton()
                    .accessibilityIdentifier("downloads.cancelAll")
            }
            #if os(tvOS)
            VStack(spacing: DownloadMetrics.rowSpacing) {
                ForEach(pending) { item in
                    QueueRow(item: item, rate: library.rates[item.id], position: positions[item.id])
                }
            }
            #else
            if folded {
                foldedSummary(pending)
            } else {
                LazyVStack(spacing: DownloadMetrics.rowSpacing) {
                    ForEach(pending) { item in
                        QueueRow(item: item, rate: library.rates[item.id], position: positions[item.id])
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            #endif
        }
        // Liquid Glass controls over the glass rows, as on the watch page.
        .environment(\.glassControls, true)
        .tvFocusSection()
        .confirmationDialog(L10n.text("Cancel all %lld cached items?", pending.count), isPresented: $confirmsCancelAll,
                            titleVisibility: .visible) {
            Button(L10n.text("Cancel All"), role: .destructive) { library.remove(pending.map(\.id)) }
        }
    }
    #endif

    #if !os(tvOS)
    /// "Caching 3 ⌄", which folds the queue to one line and back.
    private func foldButton(count: Int) -> some View {
        Button { withAnimation(.smooth(duration: 0.3)) { folded.toggle() } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                #if os(macOS)
                Text(L10n.text("Caching")).font(.title3.weight(.semibold))
                Text("\(count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                #else
                SectionHeader(title: L10n.text("Caching")).fixedSize()
                Text("\(count)").font(.headline).monospacedDigit().foregroundStyle(.secondary)
                #endif
                Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folded ? -90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .layoutPriority(1)
        .accessibilityLabel(L10n.text(folded ? "Show Caching List" : "Hide Caching List"))
        .accessibilityIdentifier("downloads.fold")
    }

    /// The folded queue: one line with how far the whole queue has got; a tap unfolds it.
    private func foldedSummary(_ pending: [DownloadItem]) -> some View {
        let fraction = pending.isEmpty ? 0 : pending.reduce(0) { $0 + $1.fraction } / Double(pending.count)
        return Button { withAnimation(.smooth(duration: 0.3)) { folded = false } } label: {
            HStack(spacing: 12) {
                GeometryReader { proxy in
                    Capsule().fill(Color.primary.opacity(0.1))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Brand.accent).frame(width: max(fraction > 0 ? 4 : 0, proxy.size.width * fraction))
                        }
                }
                .frame(height: 4)
                .animation(.smooth, value: fraction)
                Text(fraction.formatted(.percent.precision(.fractionLength(0)))).font(.subheadline).monospacedDigit()
                    .foregroundStyle(.secondary).fixedSize()
            }
            .padding(.horizontal, 16).frame(minHeight: 44)
            .glassOrFill(.regular.interactive(), Color.primary.opacity(0.045), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .transition(.opacity)
        .accessibilityLabel(L10n.text("Show Caching List"))
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
    #endif

    /// 1 for the next download to start.
    private static func queuePositions(in pending: [DownloadItem]) -> [String: Int] {
        var result: [String: Int] = [:]
        for item in pending where item.status == .queued {
            result[item.id] = result.count + 1
        }
        return result
    }
}

/// The finished shows section, observing only `completedItems` so download progress ticks don't re-group or re-diff it.
private struct DownloadedShowsSection: View {
    @Environment(Store.self) private var store
    @Binding var sort: DownloadSort
    @Binding var reversed: Bool
    @Binding var action: CachedShowAction?
    @Binding var selection: Set<String>?
    #if !os(tvOS)
    @Binding var gridSize: DownloadGridSize
    #endif
    @State private var confirmsDeleteAll = false
    #if os(tvOS)
    /// Apple TV asks for a second press instead of a dialog; moving off the button takes the question back.
    @FocusState private var deleteAllFocused: Bool
    #endif
    private var library: DownloadLibrary { .shared }

    var body: some View {
        let shows = DownloadShow.group(library.completedItems, by: sort, reversed: reversed)
        if !shows.isEmpty {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                // Sections of their own, as on a show's page: with fewer shows than columns nothing lay under
                // the sort buttons at the right, so Down from them stopped there and the shows couldn't be
                // reached (#1324).
                downloadedHeader(count: shows.count).tvFocusSection()
                #if os(tvOS)
                // Not lazy on Apple TV: the remote only moves focus to views that exist, and below a download queue
                // as tall as the screen a lazy grid had built none, so Down stopped at the queue.
                EpisodeGrid(minimum: DownloadMetrics.cardMin, spacing: Layout.gridSpacing, rowSpacing: Layout.gridRowSpacing).callAsFunction {
                    ForEach(shows) { show in card(show) }
                }
                .tvFocusSection()
                #else
                LazyVGrid(columns: gridSize.columns, spacing: gridSize.rowSpacing) {
                    ForEach(shows) { show in card(show) }
                }
                #endif
            }
            // TMDB's art for the shows this device hasn't matched yet, one at a time while the page is open.
            .task(id: shows.map(\.id)) { await DownloadArtwork.shared.load(shows) }
        }
    }

    private var showsPosters: Bool {
        #if os(tvOS)
        false
        #else
        gridSize != .wide
        #endif
    }

    /// A show with several episodes opens its page; a film (one download) plays at once. While selecting, a tap picks it.
    @ViewBuilder private func card(_ show: DownloadShow) -> some View {
        if let selection {
            let chosen = selection.contains(show.id)
            Button {
                if chosen { self.selection?.remove(show.id) } else { self.selection?.insert(show.id) }
            } label: { DownloadShowCard(show: show, selected: chosen, poster: showsPosters) }
            .downloadCardButton()
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("downloads.pick." + show.videoID)
        } else {
            browsingCard(show)
        }
    }

    @ViewBuilder private func browsingCard(_ show: DownloadShow) -> some View {
        let label = DownloadShowCard(show: show, poster: showsPosters)
        Group {
            if show.items.count == 1, let item = show.items.first {
                Button { store.playing = store.savedChannel(item) } label: { label }
                    .accessibilityLabel(L10n.text("Play %@", show.title))
            } else {
                RouteLink { DownloadShowPage(id: show.id) } label: { label }
            }
        }
        .downloadCardButton()
        .accessibilityIdentifier((show.items.count == 1 ? "downloads.single." : "downloads.show.") + show.videoID)
        .contextMenu {
            if let first = show.items.first {
                Button(L10n.text("Cache More"), menuIcon: "arrow.down.circle") { action = .more(first) }
            }
            #if os(tvOS)
            Button(L10n.text("Delete Cached Items"), menuIcon: "trash", role: .destructive) { action = .remove(show) }
            #else
            // Into Select with this show picked: the bar says how much space it frees before anything goes.
            Button(L10n.text("Delete Cached Items"), menuIcon: "trash", role: .destructive) { selection = [show.id] }
            #endif
        }
    }

    /// "Cached", how many shows, then how they are sorted and 倒序, as glass controls.
    private func downloadedHeader(count: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            SectionHeader(title: L10n.text("Cached")).fixedSize().layoutPriority(1)
            Text("\(count)").font(.headline).monospacedDigit().foregroundStyle(.secondary)
            Spacer(minLength: 12)
            #if os(macOS)
            Menu {
                Picker(L10n.text("Sort By"), selection: $sort) {
                    ForEach(DownloadSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                Text(sort.title)
            }
            .menuStyle(.button).buttonStyle(.borderless).fixedSize()
            .help(L10n.text("Sort By"))
            ReverseOrderButton(reversed: $reversed).accessibilityIdentifier("downloads.reverse")
            Button(role: .destructive) { confirmsDeleteAll = true } label: {
                Text(L10n.text("Delete All")).lineLimit(1).fixedSize()
            }
            .buttonStyle(.borderless).fixedSize()
            .accessibilityIdentifier("downloads.deleteAll")
            #else
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Menu {
                        Picker(L10n.text("Sort By"), selection: $sort) {
                            ForEach(DownloadSort.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    } label: {
                        FittingLabel(title: sort.title, symbol: "line.3.horizontal.decrease")
                    }
                    .controlButton()
                    .accessibilityLabel(L10n.text("Sort By"))
                    // Filled while the list runs the other way round.
                    ReverseOrderButton(reversed: $reversed).accessibilityIdentifier("downloads.reverse")
                    #if os(tvOS)
                    // A second press confirms: Downloads can be a page pushed from More, and a dialog on a pushed
                    // tvOS page hangs (#272).
                    Button(role: .destructive) {
                        if confirmsDeleteAll { deleteAll() } else { confirmsDeleteAll = true }
                    } label: {
                        FittingLabel(title: L10n.text(confirmsDeleteAll ? "Press Again to Delete All" : "Delete All"), symbol: "trash")
                    }
                    .controlButton()
                    .focused($deleteAllFocused)
                    .onChange(of: deleteAllFocused) { _, focused in if !focused { confirmsDeleteAll = false } }
                    .accessibilityIdentifier("downloads.deleteAll")
                    #else
                    Button(role: .destructive) { confirmsDeleteAll = true } label: {
                        FittingLabel(title: L10n.text("Delete All"), symbol: "trash")
                    }
                    .controlButton()
                    .accessibilityIdentifier("downloads.deleteAll")
                    #endif
                }
            }
            .environment(\.glassControls, true)
            #endif
        }
        // One tap clears the whole offline cache, so it confirms first. As on the songs page, it also
        // takes the downloads still on their way.
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Delete all cached videos?"), isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
            Button(L10n.text("Delete Cached Items"), role: .destructive) { deleteAll() }
        }
        #endif
    }

    private func deleteAll() {
        confirmsDeleteAll = false
        library.remove(library.items.map(\.id))
    }
}

/// Videos | Music once songs are saved too: in the window's toolbar on the Mac, beside the title, as
/// Music and Photos place theirs; a band of its own took a second row there. On iPhone and iPad it is
/// pinned under the title while the page scrolls under it; on Apple TV it is two chips over the page,
/// like the Music page's kinds.
private struct DownloadKindBar: ViewModifier {
    let music: Bool
    let comics: Bool
    @Binding var kind: DownloadsView.Kind

    func body(content: Content) -> some View {
        if music || comics {
            #if os(macOS)
            content.toolbar {
                ToolbarItem(placement: .principal) { picker.fixedSize() }
            }
            #elseif os(tvOS)
            content.safeAreaInset(edge: .top, spacing: 0) {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Chip(title: L10n.text("Videos"), selected: kind == .videos) { kind = .videos }
                        if music { Chip(title: L10n.text("Music"), selected: kind == .music) { kind = .music } }
                    }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Layout.gutter)
                .background(TVStyle.background)
                .focusSection()
            }
            #else
            content.topBar {
                picker
                    .frame(maxWidth: 320)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Layout.gutter).padding(.vertical, 8)
            }
            #endif
        } else {
            content
        }
    }

    private var picker: some View {
        Picker(L10n.text("Offline Cache"), selection: $kind) {
            Text(L10n.text("Videos")).tag(DownloadsView.Kind.videos)
            if music { Text(L10n.text("Music")).tag(DownloadsView.Kind.music) }
            if comics { Text(L10n.text("Comics")).tag(DownloadsView.Kind.comics) }
        }
        .pickerStyle(.segmented).labelsHidden()
    }
}

#if !os(tvOS)
extension DownloadGridSize {
    /// Wide cards as ever, or the same adaptive columns as Discover's See All pages: Large two to a row on every iPhone, Medium three, Small four.
    var columns: [GridItem] {
        self == .wide ? [GridItem(.adaptive(minimum: DownloadMetrics.cardMin), spacing: Layout.gridSpacing, alignment: .top)]
        : [GridItem(.adaptive(minimum: CGFloat(minimumWidth(posterWidth: Double(DiscoverLayout.posterWidth)))),
                  spacing: CGFloat(spacing(standard: Double(DiscoverLayout.spacing))), alignment: .top)]
    }
    var rowSpacing: CGFloat { self == .wide ? Layout.gridRowSpacing : self == .large ? 22 : 16 }
    var title: String {
        switch self {
        case .wide: L10n.text("Landscape Covers")
        case .large: L10n.text("Large")
        case .medium: L10n.text("Medium")
        case .small: L10n.text("Small")
        }
    }
    var symbol: String {
        switch self {
        case .wide: "rectangle.grid.1x2"
        case .large: "square.grid.2x2"
        case .medium: "square.grid.3x3"
        case .small: "square.grid.4x3.fill"
        }
    }
}

/// Offline Cache's poster size menu, as Discover's See All pages carry it.
struct DownloadGridSizeMenu: View {
    @Binding var size: DownloadGridSize
    var body: some View {
        let title = L10n.text("Poster Size")
        Menu {
            Picker(title, selection: $size) {
                ForEach(DownloadGridSize.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(title, systemImage: size.symbol)
        }
        .accessibilityIdentifier("downloads.gridSize")
        .help(title)
    }
}
#endif

enum DownloadMetrics {
    #if os(tvOS)
    static let thumb: CGFloat = 96, rowSpacing: CGFloat = 20
    /// The shows' cards, a show page's banner and its episode tiles.
    static let cardMin: CGFloat = 500, cardCorner: CGFloat = 20, banner: CGFloat = 520, episodeTile: CGFloat = 360
    #elseif os(macOS)
    static let thumb: CGFloat = 44, rowSpacing: CGFloat = 10
    static let cardMin: CGFloat = 280, cardCorner: CGFloat = 14, banner: CGFloat = 360, episodeTile: CGFloat = 200
    #else
    static let thumb: CGFloat = 46, rowSpacing: CGFloat = 10
    static let cardMin: CGFloat = 300, cardCorner: CGFloat = 16, banner: CGFloat = 280, episodeTile: CGFloat = 150
    #endif
}

/// How the downloaded shows are listed (#653).
enum DownloadSort: String, CaseIterable {
    /// Most recently finished first.
    case date
    case name
    /// Largest first.
    case size
    var title: String {
        switch self {
        case .date: L10n.text("Date Cached")
        case .name: L10n.text("Name")
        case .size: L10n.text("Size")
        }
    }
}

/// Finished episodes of one video from one source.
struct DownloadShow: Identifiable {
    let id: String
    let title: String
    let poster: URL?
    let posterHeaders: [String: String]
    let siteKey: String
    let videoID: String
    let sourceName: String
    let items: [DownloadItem]
    /// Episodes saved, the same episode from different lines once (#10864).
    var episodeCount: Int { DownloadItem.episodeCount(in: items) }
    let size: Int64
    /// When its last episode finished.
    let latest: Date
    /// The show a download belongs to: its video on its source.
    static func key(for item: DownloadItem) -> String { item.source.siteKey + "\u{1F}" + item.source.videoID }
    /// The video's key in `TMDBMatchStore`, as its page has it.
    var tmdbKey: String { TMDBMatchStore.key(source: siteKey, video: videoID) }
    /// Episodes in the order the source lists them; the shows by `sort` (most recently finished first by default), or
    /// the other way round.
    static func group(_ items: [DownloadItem], by sort: DownloadSort = .date, reversed: Bool = false) -> [DownloadShow] {
        let groups = Dictionary(grouping: items, by: key(for:))
        let shows = groups.map { key, items in
            let first = items[0]
            let ordered = DownloadItem.inEpisodeOrder(items)
            let size = ordered.reduce(0) { $0 + $1.size }
            let latest = ordered.compactMap(\.finished).max() ?? .distantPast
            return DownloadShow(id: key, title: first.title, poster: first.poster, posterHeaders: first.posterHeaders,
                                siteKey: first.source.siteKey, videoID: first.source.videoID, sourceName: first.source.siteName,
                                items: ordered, size: size, latest: latest)
        }
        // The id breaks ties, so shows of one name or size keep their places between updates.
        let sorted = shows.sorted { a, b in
            switch sort {
            case .date: if a.latest != b.latest { return a.latest > b.latest }
            case .name:
                let order = a.title.localizedStandardCompare(b.title)
                if order != .orderedSame { return order == .orderedAscending }
            case .size: if a.size != b.size { return a.size > b.size }
            }
            return a.id < b.id
        }
        return reversed ? sorted.reversed() : sorted
    }
}

enum DownloadFormat {
    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file) }
    static func rate(_ bytes: Double) -> String { L10n.text("%@/s", size(Int64(bytes))) }
    static func remaining(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.calendar?.locale = L10n.locale
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : seconds >= 60 ? [.minute] : [.second]
        formatter.maximumUnitCount = 2
        return L10n.text("%@ left", formatter.string(from: max(1, seconds)) ?? "")
    }
}

/// The page before anything is downloaded: what the page is for, the way to start, and the room there is.
private struct EmptyDownloads: View {
    let available: Int64?
    let browse: () -> Void
    var body: some View {
        EmptyPage(symbol: "arrow.down", title: L10n.text("Nothing Cached"),
                  message: L10n.text("Choose Cache on a video's page to keep episodes for watching offline."),
                  action: L10n.text("Browse Sources"), actionSymbol: AppSection.sites.icon, perform: browse) {
            if let available {
                Label(L10n.text("%@ available on this device", DownloadFormat.size(available)), systemImage: "internaldrive")
            }
        }
    }
}

/// Space used by downloads against the rest of the device, as one bar.
private struct StorageCard: View {
    let usage: DownloadLibrary.Usage
    /// Downloaded songs, kept apart from the episodes.
    var songs: Int64 = 0
    var body: some View {
        let downloads = usage.downloads + songs
        let capacity = usage.capacity ?? 0
        let free = usage.available ?? 0
        let other = max(0, capacity - free - downloads)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "internaldrive.fill").foregroundStyle(Brand.accent).accessibilityHidden(true)
                Text(L10n.text("Storage")).font(.headline)
                Spacer(minLength: 8)
                if usage.available != nil {
                    Text(L10n.text("%@ free", DownloadFormat.size(free))).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(DownloadFormat.size(downloads)).font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
                Text(L10n.text("used by the cache")).font(.subheadline).foregroundStyle(.secondary)
            }
            if capacity > 0 {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let share = { (bytes: Int64) in width * CGFloat(Double(bytes) / Double(capacity)) }
                    HStack(spacing: 2) {
                        Rectangle().fill(Brand.cyan).frame(width: downloads > 0 ? max(4, share(downloads)) : 0)
                        Rectangle().fill(Color.primary.opacity(0.28)).frame(width: share(other))
                        Rectangle().fill(Color.primary.opacity(0.08))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: DownloadMetrics.thumb > 60 ? 16 : 10)
                .accessibilityHidden(true)
                HStack(spacing: 18) {
                    legend(Brand.cyan, L10n.text("Offline Cache"), downloads)
                    legend(Color.primary.opacity(0.28), L10n.text("Other"), other)
                    legend(Color.primary.opacity(0.12), L10n.text("Free"), free)
                }
                .font(.caption)
            }
            #if os(tvOS)
            Text(L10n.text("tvOS may remove cached videos when Apple TV runs low on storage.")).font(.caption).foregroundStyle(.secondary)
            #endif
        }
        .padding(DownloadMetrics.thumb > 60 ? 28 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel(cornerRadius: 22)
        .accessibilityElement(children: .combine)
        #if os(tvOS)
        // Focusable so the remote can scroll back up to it.
        .focusable()
        #endif
    }
    private func legend(_ color: Color, _ title: String, _ bytes: Int64) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).foregroundStyle(.secondary)
            Text(DownloadFormat.size(bytes)).monospacedDigit()
        }.lineLimit(1)
    }
}

/// A download in the queue: progress, speed and its controls.
private struct QueueRow: View {
    let item: DownloadItem
    let rate: Double?
    let position: Int?
    @Environment(Store.self) private var store
    private var library: DownloadLibrary { .shared }
    var body: some View {
        #if os(macOS)
        macRow.contextMenu { menu }
        #else
        regularRow.contextMenu { menu }
        #endif
    }

    /// Plays what is cached so far and fetches the rest as it goes, while the caching carries on (#1264).
    private func play() { store.playing = store.savedChannel(item) }

    @ViewBuilder private var menu: some View {
        if item.playsWhileCaching {
            Button(L10n.text("Play Now"), menuIcon: "play.fill", action: play)
        } else if item.streams == false {
            // A file its server sends whole, or one in two halves: nothing of it plays until all of it is here.
            Button(L10n.text("Plays After Caching Finishes"), systemImage: "play.slash") {}.disabled(true)
        }
        if item.status == .queued, (position ?? 1) > 1 {
            Button(L10n.text("Cache Next"), menuIcon: "arrow.up.to.line") { library.prioritize(item.id) }
        }
        Button(L10n.text("Cancel Caching"), menuIcon: "xmark", role: .destructive) { library.remove([item.id]) }
    }

    #if os(macOS)
    /// A row of the grouped queue, as in Safari's downloads: the title, then the episode and quality, a thin bar,
    /// the numbers, and small round controls.
    private var macRow: some View {
        let detail = [item.episode == item.title ? nil : item.episode, item.quality].compactMap { $0?.isEmpty == false ? $0 : nil }
        let tint = item.status == .failed ? Brand.rose : item.status == .paused || item.status == .queued ? Color.secondary : Brand.accent
        return HStack(spacing: 14) {
            poster(width: 40, corner: 5)
                .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.1)).allowsHitTesting(false) }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.body.weight(.semibold)).lineLimit(1).help(item.title)
                if !detail.isEmpty {
                    Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                GeometryReader { proxy in
                    Capsule().fill(Color.primary.opacity(0.1))
                        .overlay(alignment: .leading) {
                            Capsule().fill(tint).frame(width: max(item.fraction > 0 ? 4 : 0, proxy.size.width * item.fraction))
                        }
                }
                .frame(height: 4).padding(.vertical, 2)
                .animation(.smooth, value: item.fraction)
                .accessibilityHidden(true)
                Text(status(compact: false)).font(.caption).monospacedDigit().lineLimit(1)
                    .foregroundStyle(item.status == .failed ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.secondary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                switch item.status {
                case .paused, .failed:
                    roundControl(item.status == .failed ? "arrow.clockwise.circle.fill" : "play.circle.fill",
                                 L10n.text(item.status == .failed ? "Retry" : "Resume")) { library.resume(item.id) }
                case .finishing, .queued: EmptyView()
                default:
                    roundControl("pause.circle.fill", L10n.text("Pause")) { library.pause(item.id) }
                }
                roundControl("xmark.circle.fill", L10n.text("Cancel Caching")) { library.remove([item.id]) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func roundControl(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 22)).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
    #endif

    private var regularRow: some View {
        HStack(spacing: 14) {
            poster(width: DownloadMetrics.thumb, corner: 8)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.title).font(.headline).lineLimit(1)
                    Text(item.episode).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if let quality = item.quality { Pill(text: quality) }
                }
                ProgressView(value: item.fraction)
                    .tint(item.status == .failed ? Brand.rose : item.status == .paused ? Color.secondary : Brand.accent)
                // One line: drop the byte counts when the full status doesn't fit (phones).
                ViewThatFits(in: .horizontal) {
                    Text(status(compact: false)).fixedSize()
                    Text(status(compact: true)).lineLimit(item.status == .failed ? 2 : 1)
                }
                .font(.caption).monospacedDigit()
                .foregroundStyle(item.status == .failed ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.secondary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                #if os(tvOS)
                // The remote can't reach a poster in the row, so Play Now is a control of its own there.
                if item.playsWhileCaching { control("play.rectangle.fill", L10n.text("Play Now"), action: play).accessibilityIdentifier("downloads.playNow") }
                #endif
                switch item.status {
                case .paused, .failed:
                    control(item.status == .failed ? "arrow.clockwise" : "play.fill", L10n.text(item.status == .failed ? "Retry" : "Resume")) { library.resume(item.id) }
                case .finishing: EmptyView()
                default:
                    control("pause.fill", L10n.text("Pause")) { library.pause(item.id) }
                }
                control("xmark", L10n.text("Cancel Caching")) { library.remove([item.id]) }
            }
        }
        .padding(DownloadMetrics.thumb > 60 ? 18 : 12)
        .contentPanel(cornerRadius: 18)
    }

    /// The poster: once the download can play while it is cached (#1264), a button with a play mark over it.
    @ViewBuilder private func poster(width: CGFloat, corner: CGFloat) -> some View {
        let art = Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).frame(width: width)
            .overlay { PosterImage(url: item.poster, headers: item.posterHeaders) }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        #if os(tvOS)
        art
        #else
        if item.playsWhileCaching {
            Button(action: play) {
                art.overlay {
                    Image(systemName: "play.fill").font(.system(size: width * 0.28, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: width * 0.62, height: width * 0.62)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Play Now"))
            .accessibilityIdentifier("downloads.playNow")
            .help(L10n.text("Play Now"))
        } else {
            art
        }
        #endif
    }

    private func status(compact: Bool) -> String {
        let percent = Int((item.fraction * 100).rounded(.down))
        let amount = item.expected.map { L10n.text("%@ of %@", DownloadFormat.size(item.received), DownloadFormat.size($0)) }
            ?? DownloadFormat.size(item.received)
        switch item.status {
        case .queued:
            return position.map { L10n.text("Waiting · #%lld in queue", $0) } ?? L10n.text("Waiting")
        case .downloading:
            guard item.kind != nil else { return L10n.text("Getting the video link…") }
            var parts = compact ? ["\(percent)%"] : ["\(percent)%", amount]
            if let rate, rate > 1024 {
                parts.append(DownloadFormat.rate(rate))
                if let expected = item.expected, expected > item.received { parts.append(DownloadFormat.remaining(Double(expected - item.received) / rate)) }
            }
            return parts.joined(separator: " · ")
        case .finishing: return L10n.text("Finishing…")
        case .paused: return L10n.text("Paused") + " · \(percent)%" + (compact ? "" : " · " + amount)
        case .failed: return item.failure ?? L10n.text("Caching failed")
        case .completed: return ""
        }
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: DownloadMetrics.thumb > 60 ? 24 : 13, weight: .semibold)).frame(width: DownloadMetrics.thumb > 60 ? 32 : 18)
        }
        .controlButton()
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A control's title and symbol, or the symbol alone where the row has no room for both (a phone held upright).
private struct FittingLabel: View {
    let title: String
    let symbol: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: symbol).lineLimit(1).fixedSize()
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        }
    }
}

/// 倒序 (#653): turns a list of downloads the other way round. Filled while it is (white, as a chosen chip, on Apple TV).
struct ReverseOrderButton: View {
    @Binding var reversed: Bool
    var body: some View {
        Button { reversed.toggle() } label: {
            Image(systemName: "arrow.up.arrow.down")
                #if os(macOS)
                .foregroundStyle(reversed ? Brand.accent : Color.secondary)
                .frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                #endif
        }
        #if os(macOS)
        .buttonStyle(.borderless)
        #elseif os(tvOS)
        .glassPill(selected: reversed)
        #else
        .controlButton(prominent: reversed)
        #endif
        .help(L10n.text("Reverse Order"))
        .accessibilityLabel(L10n.text("Reverse Order"))
        .accessibilityAddTraits(reversed ? .isSelected : [])
    }
}

extension View {
    /// A show's card: on Apple TV the whole card lifts with a glass rim, elsewhere it presses like other cards.
    @ViewBuilder fileprivate func downloadCardButton() -> some View {
        #if os(tvOS)
        panelCardButton(cornerRadius: DownloadMetrics.cardCorner)
        #else
        cardButton()
        #endif
    }
}

/// TMDB's pictures and facts for the downloaded shows (#653). First the match the video's page found, kept on this
/// device however old it is, so it shows offline too; or the work the viewer picked on that page. A show never looked
/// up is looked up once with what its download knows, one show at a time while the page is open. Shows TMDB doesn't
/// have, and sources it doesn't cover (short dramas, Bilibili), keep the source's cover.
@MainActor @Observable final class DownloadArtwork {
    static let shared = DownloadArtwork()
    struct Entry {
        let details: TMDBMatch.Details
        let numbering: TMDBMatch.Numbering
        let offset: Int
    }
    private(set) var entries: [String: Entry] = [:]
    /// Shows looked at in this run of the app, found or not.
    @ObservationIgnored private var tried: Set<String> = []

    func details(for show: DownloadShow) -> TMDBMatch.Details? { entries[show.tmdbKey]?.details }

    /// TMDB's episode for each of the show's downloads (by download id), where its season lines up.
    func episodes(of show: DownloadShow) -> [String: TMDBMatch.EpisodeInfo] {
        guard let entry = entries[show.tmdbKey], entry.details.season != nil else { return [:] }
        let mapped = entry.details.episodes(for: show.items.map(\.episode), numbering: entry.numbering, offset: entry.offset)
        var result: [String: TMDBMatch.EpisodeInfo] = [:]
        for (item, info) in zip(show.items, mapped) { result[item.id] = info }
        return result
    }

    /// The show's own pictures, for the episodes TMDB has no still for: TMDB's, else the cover the download
    /// kept, with the headers it wants — a show TMDB doesn't know still has its cover.
    func backdrops(for show: DownloadShow) -> (urls: [URL], headers: [String: String]) {
        if let details = details(for: show) {
            if let stills = details.stills, !stills.isEmpty { return (stills, [:]) }
            if let backdrop = details.backdrop { return ([backdrop], [:]) }
        }
        return ([show.poster].compactMap { $0 }, show.posterHeaders)
    }

    func load(_ shows: [DownloadShow]) async {
        guard TMDBMatch.enabled else { return }
        for show in shows where !tried.contains(show.tmdbKey) {
            guard !Task.isCancelled else { return }
            let key = show.tmdbKey
            tried.insert(key)
            if let entry = await Self.resolve(show) {
                withAnimation(.smooth(duration: 0.35)) { entries[key] = entry }
            } else if Task.isCancelled {
                // The page closed during the lookup: try again when it opens.
                tried.remove(key)
            }
        }
    }

    private static func resolve(_ show: DownloadShow) async -> Entry? {
        guard !TMDBMatch.skipsSource(key: show.siteKey, api: "") else { return nil }
        let store = TMDBMatchStore.shared, key = show.tmdbKey
        // Answers the download's own lookup found, kept apart from the page's: the page asks with the source's
        // details (year, synopsis, every episode), and its answer wins once it has one.
        let own = "download|" + key
        let kept = await store.kept(for: key)
        if let choice = await store.choice(for: key) {
            guard case .work(let type, let id, let season) = choice,
                  let details = try? await TMDBMatch.details(type, id: id, season: season) else { return nil }
            return Entry(details: details, numbering: kept?.match?.numbering ?? kept?.numbering ?? .season, offset: 0)
        }
        if let entry = entry(kept) { return entry }
        // The page asked lately and TMDB has no single match for it: neither would this.
        if await store.answer(for: key) != nil { return nil }
        if let entry = entry(await store.kept(for: own)) { return entry }
        if await store.answer(for: own) != nil { return nil }
        var request = TMDBMatch.Request(video: Video(id: show.videoID, name: show.title),
                                        source: TMDBMatch.SourceRef(key: show.siteKey, name: show.sourceName))
        request.episodes = show.items.prefix(400).map { String($0.episode.prefix(60)) }
        guard !TMDBMatch.labeledNotOnTMDB(request) else { return nil }
        do {
            let answer = try await TMDBMatch.lookup(request) { _ in }
            await store.save(answer, for: own)
            return entry(answer)
        } catch {
            if !Task.isCancelled { Diagnostics.shared.record(.warning, "tmdb", "download lookup failed: \(error.localizedDescription)") }
            return nil
        }
    }

    private static func entry(_ answer: TMDBMatch.Answer?) -> Entry? {
        guard let answer, answer.status == .matched, let details = answer.details else { return nil }
        return Entry(details: details, numbering: answer.match?.numbering ?? answer.numbering,
                     offset: answer.match.flatMap { $0.id == details.id ? $0.offset : nil } ?? 0)
    }
}

/// A downloaded show on the Downloads page: its picture with TMDB's logo over it, then the name and what is saved. On
/// iPhone, iPad and Mac it can be a poster instead (`DownloadGridSize`, #9773).
private struct DownloadShowCard: View {
    @Environment(Store.self) private var store
    let show: DownloadShow
    /// Picked (or not) while selecting; nil otherwise.
    var selected: Bool? = nil
    var poster = false
    var body: some View {
        let details = DownloadArtwork.shared.details(for: show)
        let shape = RoundedRectangle(cornerRadius: poster ? 12 : DownloadMetrics.cardCorner, style: .continuous)
        let watched = watched
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(poster ? 2.0 / 3.0 : 16.0 / 9.0, contentMode: .fit)
                .overlay {
                    if !poster { DownloadShowArt(show: show, details: details) }
                    else if let url = details?.poster { PosterImage(url: url) }
                    else { PosterImage(url: show.poster, headers: show.posterHeaders) }
                }
                .overlay(alignment: .topTrailing) { if show.episodeCount > 1 { badge } }
                #if !os(tvOS)
                .overlay(alignment: .bottomTrailing) { if let watched { watched.progress.badge.padding(poster ? 6 : 8) } }
                .overlay(alignment: .topLeading) { if let selected { DownloadPickMark(selected: selected).padding(poster ? 6 : 8) } }
                #endif
                .clipShape(shape)
                .overlay { shape.strokeBorder(selected == true ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Color.white.opacity(0.12)), lineWidth: selected == true ? 2 : 1) }
                .opacity(selected == false ? 0.6 : 1)
                .animation(.smooth(duration: 0.2), value: selected)
            VStack(alignment: .leading, spacing: 3) {
                Text(details?.name ?? show.title).font(poster ? .subheadline : .headline).lineLimit(1)
                if let watched {
                    // A show's line names the episode, as Continue Watching does.
                    Text(show.items.count > 1 ? EpisodeRow.title(watched.item.episode) + " · " + watched.progress.label : watched.progress.label)
                        .font(.caption).monospacedDigit().lineLimit(1)
                }
                Text(caption(details)).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Where the film was left, or for a show the episode its Play goes on with, when that one was started (#4484).
    private var watched: (item: DownloadItem, progress: DownloadWatchProgress)? {
        let item = show.items.count == 1 ? show.items.first : DownloadItem.continuation(in: show.items) { store.cachedProgress($0) }
        guard let item, let progress = store.cachedProgress(item), show.items.count == 1 || !progress.completed else { return nil }
        return (item, progress)
    }

    /// "2024 · 剧情 · 玩偶 · 4.2 GB": TMDB's year and genre, then the source and the space it takes.
    private func caption(_ details: TMDBMatch.Details?) -> String {
        let facts = details.map { [$0.year.map(String.init), $0.genres.first].compactMap { $0 } } ?? []
        return (facts + [SourceLabel(show.sourceName).text, DownloadFormat.size(show.size)]).joined(separator: " · ")
    }

    private var badge: some View {
        Text(L10n.text("%lld episodes", show.episodeCount))
            .font(.caption.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, poster ? 6 : 10).padding(.vertical, poster ? 3 : 5)
            #if os(tvOS)
            .background(.black.opacity(0.55), in: Capsule())
            #else
            .glassSurface(.regular, in: Capsule())
            #endif
            .foregroundStyle(.white).environment(\.colorScheme, .dark)
            .padding(poster ? 6 : DownloadMetrics.cardCorner * 0.5)
    }
}

/// A show's picture: TMDB's backdrop with its logo, else the source's cover centred on a blur of itself, which also
/// stands under the backdrop until it is in (or when it can't load, offline).
private struct DownloadShowArt: View {
    let show: DownloadShow
    let details: TMDBMatch.Details?
    @State private var backdropAspect: CGFloat?
    @State private var logoAspect: CGFloat?
    var body: some View {
        let backdrop = details?.backdrop
        let hasBackdrop = backdrop.map { backdropAspect != nil || TMDBArtwork.cached($0) != nil } ?? false
        let cachedLogoAspect = details?.logo.flatMap(TMDBArtwork.cached).map { CGFloat($0.width) / CGFloat(max($0.height, 1)) }
        let resolvedLogoAspect = logoAspect ?? cachedLogoAspect
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .bottomLeading) {
                Color(white: 0.12)
                if !hasBackdrop {
                    PosterImage(url: show.poster, headers: show.posterHeaders, symbol: nil)
                        .frame(width: size.width, height: size.height).clipped()
                        .blur(radius: 30, opaque: true).scaleEffect(1.3)
                        .overlay(Color.black.opacity(0.3))
                }
                if let backdrop {
                    TMDBArtwork(url: backdrop, maxPixels: 1280, aspect: $backdropAspect)
                        .frame(width: size.width, height: size.height).clipped()
                } else {
                    let height = size.height * 0.84
                    PosterImage(url: show.poster, headers: show.posterHeaders)
                        .frame(width: height * 2 / 3, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                        .frame(width: size.width, height: size.height)
                }
                if let logo = details?.logo {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                    // Wide logos get a width limit, tall ones a height limit.
                    let aspect = max(resolvedLogoAspect ?? 3, 0.5)
                    let width = min(size.width * 0.5, size.height * 0.3 * aspect)
                    TMDBArtwork(url: logo, maxPixels: 600, fill: false, aspect: $logoAspect)
                        .frame(width: width, height: width / aspect)
                        .opacity(resolvedLogoAspect == nil ? 0 : 1)
                        .shadow(color: .black.opacity(0.4), radius: 8)
                        .padding(size.width * 0.045)
                }
            }
        }
        .onChange(of: backdrop) { backdropAspect = nil }
        .onChange(of: details?.logo) { logoAspect = nil }
        .accessibilityHidden(true)
    }
}

/// One downloaded show (#653): TMDB's banner (one made from the cover when TMDB doesn't have it), its story, and the
/// saved episodes as tiles with TMDB's stills and titles, in the source's order or, with 倒序, the other way round.
struct DownloadShowPage: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @StoredSetting("downloads.episodesReversed") private var reversed = false
    @State private var action: CachedShowAction?
    @State private var coverAspect: CGFloat?
    /// The episodes picked to delete (#6281); nil while not selecting.
    @State private var selection: Set<String>?
    private var library: DownloadLibrary { .shared }
    private var artwork: DownloadArtwork { .shared }

    var body: some View {
        let show = DownloadShow.group(library.completedItems.filter { DownloadShow.key(for: $0) == id }).first
        Group {
            if let show { content(show) } else { Color.clear }
        }
        .screenBackdrop()
        .screenTitle(show.map { artwork.details(for: $0)?.name ?? $0.title } ?? "")
        // Its last episode deleted: back to Downloads.
        .onChange(of: show == nil) { _, gone in if gone { dismiss() } }
        .task { if let show { await artwork.load([show]) } }
        .cachedShowAction($action)
        #if !os(tvOS)
        .toolbar {
            if selection != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { selection = nil }.accessibilityIdentifier("downloads.select")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let show, selection != nil {
                DownloadEpisodesDeleteBar(show: show, selection: $selection).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: selection == nil)
        #endif
    }

    private func content(_ show: DownloadShow) -> some View {
        let details = artwork.details(for: show)
        return ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                    banner(show, details)
                    // Under TMDB's banner: what is saved, then the story.
                    if let details {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(summary(show)).font(.subheadline.weight(.semibold)).monospacedDigit()
                            if !details.story.isEmpty {
                                Text(details.story).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                            }
                        }
                        .frame(maxWidth: TMDBBannerMetrics.textWidth, alignment: .leading)
                    }
                }
                .tvFocusSection()
                episodes(show, details)
            }
            .pageContainer()
        }
    }

    /// "玩偶 · 4 集 · 1.2 GB": the source, how many episodes are saved and the space they take.
    private func summary(_ show: DownloadShow) -> String {
        let count = show.episodeCount == 1 ? L10n.text("1 episode") : L10n.text("%lld episodes", show.episodeCount)
        return [SourceLabel(show.sourceName).text, count, DownloadFormat.size(show.size)].joined(separator: " · ")
    }

    @ViewBuilder private func banner(_ show: DownloadShow, _ details: TMDBMatch.Details?) -> some View {
        Group {
            if let details, let backdrop = details.backdrop {
                TMDBBanner(details: details, backdrop: backdrop, unmatched: "") { actions(show) }
            } else {
                PosterBanner(poster: show.poster, headers: show.posterHeaders, title: show.title, subtitle: summary(show), aspect: $coverAspect) {
                    actions(show)
                }
            }
        }
        .frame(height: DownloadMetrics.banner)
    }

    /// Actions on the cached show, above its episode grid.
    private func actions(_ show: DownloadShow) -> some View {
        HStack(spacing: 10) {
            if let first = show.items.first {
                // The episode watched last, or the one after it once that is finished, as Continue on a video's page
                // (#4484); the first when none was watched.
                let next = DownloadItem.continuation(in: show.items) { store.cachedProgress($0) }
                Button { store.playing = store.savedChannel(next ?? first) } label: {
                    Label(L10n.text(next == nil ? "Play" : "Continue"), systemImage: "play.fill").lineLimit(1).fixedSize()
                }
                .controlButton(prominent: true)
            }
            if let first = show.items.first {
                Button { action = .more(first) } label: {
                    FittingLabel(title: L10n.text("Cache More"), symbol: "arrow.down.circle")
                }.controlButton().accessibilityIdentifier("downloads.more")
            }
            Button(role: .destructive) {
                #if os(tvOS)
                action = .remove(show)
                #else
                // Select on the page itself: the episodes get checkmarks and the bar below deletes them (#6281).
                selection = []
                #endif
            } label: {
                FittingLabel(title: L10n.text("Delete Cached Items"), symbol: "trash")
            }
            .controlButton().accessibilityIdentifier("downloads.manage")
        }
        .environment(\.glassControls, true)
    }

    private func episodes(_ show: DownloadShow, _ details: TMDBMatch.Details?) -> some View {
        let infos = artwork.episodes(of: show), backdrops = artwork.backdrops(for: show)
        let items = reversed ? Array(show.items.reversed()) : show.items
        return VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            HStack(alignment: .center, spacing: 10) {
                SectionHeader(title: L10n.text("Episodes"))
                Text("\(show.episodeCount)").font(.headline).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if details != nil { TMDBBadge() }
                ReverseOrderButton(reversed: $reversed)
                    .environment(\.glassControls, true)
                    .accessibilityIdentifier("downloads.episodes.reverse")
            }
            .tvFocusSection()
            #if os(tvOS)
            // Not lazy on Apple TV, as on the Downloads page: the remote only moves to tiles that exist.
            EpisodeGrid(minimum: DownloadMetrics.episodeTile, spacing: Layout.gridSpacing, rowSpacing: Layout.gridRowSpacing).callAsFunction {
                ForEach(items) { item in tile(item, info: infos[item.id], backdrops: backdrops) }
            }
            .tvFocusSection()
            #else
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DownloadMetrics.episodeTile), spacing: Layout.gridSpacing, alignment: .top)],
                      spacing: Layout.gridRowSpacing) {
                ForEach(items) { item in tile(item, info: infos[item.id], backdrops: backdrops) }
            }
            #endif
        }
    }

    private func tile(_ item: DownloadItem, info: TMDBMatch.EpisodeInfo?,
                      backdrops: (urls: [URL], headers: [String: String])) -> some View {
        let watched = store.cachedProgress(item)
        let progress = watched?.label
        let detail = [progress, item.quality, DownloadFormat.size(item.size)].compactMap { $0 }.joined(separator: " · ")
        let picked = selection.map { $0.contains(item.id) }
        return Button {
            if let picked {
                if picked { selection?.remove(item.id) } else { selection?.insert(item.id) }
            } else {
                store.playing = store.savedChannel(item)
            }
        } label: {
            TMDBEpisodeTile(name: EpisodeRow.title(item.episode), info: info, detail: EpisodeFileInfo.Detail(text: detail), width: nil,
                            backdrops: backdrops.urls, backdropHeaders: backdrops.headers, source: item.episode)
                #if !os(tvOS)
                // In the picture's top corner: its foot holds TMDB's running time.
                .overlay(alignment: .topTrailing) { if let watched, picked == nil { watched.badge.padding(6) } }
                .overlay(alignment: .topLeading) { if let picked { DownloadPickMark(selected: picked).padding(6) } }
                .opacity(picked == false ? 0.6 : 1)
                .animation(.smooth(duration: 0.2), value: picked)
                #endif
        }
        .cardButton()
        .accessibilityLabel(L10n.text("Play %@", item.episode))
        .accessibilityValue(progress ?? "")
        .accessibilityIdentifier("downloads.play." + item.source.episodeID)
        .contextMenu {
            if selection == nil {
                Button(L10n.text("Delete from Cache"), menuIcon: "trash", role: .destructive) { library.remove([item.id]) }
            }
        }
    }
}

private extension DownloadWatchProgress {
    var label: String {
        if completed { return L10n.text("Finished · Watch again") }
        let time = EpisodeSkipSettings.formatTime(position)
        return L10n.text("Watched to %@", duration > 0 ? time + " / " + EpisodeSkipSettings.formatTime(duration) : time)
    }

    #if !os(tvOS)
    /// Continue Watching's ring and percentage, or its checkmark once finished (#4484); none without a length.
    @ViewBuilder var badge: some View {
        if duration > 0 { HistoryProgressBadge(progress: position / duration, finished: completed) }
    }
    #endif
}

private enum CachedShowAction: Identifiable {
    case more(DownloadItem)
    case remove(DownloadShow)
    var id: String {
        switch self {
        case .more(let item): "more-" + item.id
        case .remove(let show): "remove-" + show.id
        }
    }

    @ViewBuilder var content: some View {
        switch self {
        case .more(let item): MoreCachedEpisodes(item: item)
        case .remove(let show): RemoveCachedEpisodes(show: show)
        }
    }
}

private extension View {
    @ViewBuilder func cachedShowAction(_ action: Binding<CachedShowAction?>) -> some View {
        #if os(tvOS)
        // A tvOS fullScreenCover is transparent underneath, so the content brings its own
        // backdrop; without one the delete page floats unreadably over the cache page (#5269).
        fullScreenCover(item: action) { $0.content.screenBackdrop() }
        #else
        sheet(item: action) { $0.content }
        #endif
    }
}

private struct MoreCachedEpisodes: View {
    let item: DownloadItem
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var listing: (video: Video, site: Site, flag: String, episodes: [Episode])?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let listing {
                DownloadPicker(video: listing.video, site: listing.site, flag: listing.flag, episodes: listing.episodes)
            } else {
                VStack(spacing: 16) {
                    if let failure {
                        Text(failure)
                        Button(L10n.text("Retry")) { attempt += 1 }
                    } else { ProgressView(L10n.text("Loading…")) }
                    Button(L10n.text("Cancel")) { dismiss() }
                }.padding()
            }
        }
        .task(id: attempt) {
            failure = nil
            do {
                let client = try store.downloadClient(for: item)
                let video = try await client.detail(item.source.videoID)
                try Task.checkCancellation()
                guard video.id == item.source.videoID, !video.episodes.isEmpty else {
                    throw TVError.unsupported(L10n.text("The API did not return video details."))
                }
                let flag = video.episodes.contains { $0.flag == item.source.flag } ? item.source.flag : video.episodes[0].flag
                listing = (video, client.site, flag, video.episodes.filter { $0.flag == flag })
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}

private struct RemoveCachedEpisodes: View {
    let show: DownloadShow
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(show.title).font(.headline)
            Text(L10n.text("Select episodes to delete")).font(.title2.bold())
            Button(L10n.text(selection.count == show.items.count ? "Deselect All" : "Select All")) {
                selection = selection.count == show.items.count ? [] : Set(show.items.map(\.id))
            }.controlButton()
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(show.items) { item in
                        Button {
                            if !selection.insert(item.id).inserted { selection.remove(item.id) }
                        } label: {
                            Label(item.episode, systemImage: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .controlButton()
                        .accessibilityAddTraits(selection.contains(item.id) ? [.isSelected] : [])
                        .accessibilityIdentifier("downloads.select." + item.source.episodeID)
                    }
                }.padding(8)
            }.tvFocusSection()
            HStack {
                Button(L10n.text("Cancel")) { dismiss() }.controlButton()
                Button(L10n.text("Delete %lld episodes", selection.count), role: .destructive) { confirming = true }
                    .controlButton().disabled(selection.isEmpty)
                    .accessibilityIdentifier("downloads.deleteSelection")
            }.tvFocusSection()
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 320)
        #endif
        .confirmationDialog(L10n.text("Delete %lld episodes", selection.count), isPresented: $confirming, titleVisibility: .visible) {
            Button(L10n.text("Delete from Cache"), role: .destructive) {
                DownloadLibrary.shared.remove(Array(selection))
                dismiss()
            }
        }
    }
}

#if !os(tvOS)
/// A card's tick while selecting, as on Playback History's cards.
private struct DownloadPickMark: View {
    let selected: Bool
    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title2).symbolRenderingMode(.palette)
            .foregroundStyle(selected ? Brand.onAccent : .white, selected ? Brand.accent : .black.opacity(0.35))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

/// Select All and Delete, floating over the page while selecting (#6281, #6401), as Playback History's bar. Delete says
/// how many and the space they take, and asks first with the space it frees.
private struct DownloadDeleteBar: View {
    let count: Int
    let bytes: Int64
    let everything: Bool
    /// Episodes still caching go too: the dialog says so.
    var cancelsCaching = false
    let toggleAll: () -> Void
    let delete: () -> Void
    @State private var confirming = false

    var body: some View {
        let size = DownloadFormat.size(bytes)
        GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                Button(L10n.text(everything ? "Deselect All" : "Select All"), action: toggleAll)
                    .controlButton().accessibilityIdentifier("downloads.selectAll")
                Button { confirming = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                        Text(L10n.text("Delete (%lld)", count)).contentTransition(.numericText())
                        if count > 0 { Text(size).monospacedDigit().opacity(0.7) }
                    }
                    .lineLimit(1).fixedSize()
                }
                .controlButton(prominent: true).disabled(count == 0)
                .accessibilityIdentifier("downloads.deleteSelected")
                .confirmationDialog(count == 1 ? L10n.text("Delete the selected item?") : L10n.text("Delete %lld selected items?", count), isPresented: $confirming, titleVisibility: .visible) {
                    Button(L10n.text("Delete from Cache"), role: .destructive, action: delete).accessibilityIdentifier("downloads.confirmDelete")
                } message: {
                    Text(L10n.text(cancelsCaching ? "Frees %@ on this device. Their episodes still caching are cancelled too." : "Frees %@ on this device.", size))
                }
            }
        }
        .animation(.smooth(duration: 0.2), value: count)
        .appControlSize(.large)
        .padding(.horizontal, Layout.gutter).padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
    }
}

/// The Downloads page's bar: a picked show goes whole, with its episodes still caching (the show is leaving the device).
/// Its own view, so the queue's progress ticks redraw only the bar.
private struct DownloadShowsDeleteBar: View {
    @Binding var selection: Set<String>?
    private var library: DownloadLibrary { .shared }
    var body: some View {
        let shows = DownloadShow.group(library.completedItems)
        let chosen = shows.filter { selection?.contains($0.id) == true }
        let keys = Set(chosen.map(\.id))
        let caching = library.pendingItems.filter { keys.contains(DownloadShow.key(for: $0)) }
        let bytes = chosen.reduce(Int64(0)) { $0 + $1.size } + caching.reduce(Int64(0)) { $0 + $1.received }
        DownloadDeleteBar(count: chosen.count, bytes: bytes, everything: !shows.isEmpty && chosen.count == shows.count,
                          cancelsCaching: !caching.isEmpty,
                          toggleAll: { selection = !shows.isEmpty && chosen.count == shows.count ? [] : Set(shows.map(\.id)) },
                          delete: {
                              library.remove(chosen.flatMap { $0.items.map(\.id) } + caching.map(\.id))
                              selection = nil
                          })
    }
}

/// A show page's bar: the picked episodes.
private struct DownloadEpisodesDeleteBar: View {
    let show: DownloadShow
    @Binding var selection: Set<String>?
    var body: some View {
        let chosen = show.items.filter { selection?.contains($0.id) == true }
        let everything = chosen.count == show.items.count
        DownloadDeleteBar(count: chosen.count, bytes: chosen.reduce(Int64(0)) { $0 + $1.size }, everything: everything,
                          toggleAll: { selection = everything ? [] : Set(show.items.map(\.id)) },
                          delete: {
                              DownloadLibrary.shared.remove(chosen.map(\.id))
                              selection = nil
                          })
    }
}
#endif

#if os(tvOS)
/// LazyVGrid's adaptive columns, built all at once, for the same reason as the list of shows: a lazy grid below
/// the screen has no episodes yet for the remote to move to.
private struct EpisodeGrid: SwiftUI.Layout {
    let minimum: CGFloat
    let spacing: CGFloat
    let rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // SwiftUI can ask for the size at an unbounded width (.infinity), not only an unspecified one; Int(_:)
        // in columns(_:) traps on that (TestFlight crash on iPad, build 44, opening Downloads).
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimum
        let rows = rows(subviews, width: width)
        return CGSize(width: width, height: rows.reduce(0) { $0 + $1.height } + rowSpacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cell = cellWidth(bounds.width)
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            for (column, index) in row.indices.enumerated() {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (cell + spacing), y: y),
                                      proposal: ProposedViewSize(width: cell, height: row.height))
            }
            y += row.height + rowSpacing
        }
    }

    private func columns(_ width: CGFloat) -> Int { max(1, Int((width + spacing) / (minimum + spacing))) }
    private func cellWidth(_ width: CGFloat) -> CGFloat {
        let count = CGFloat(columns(width))
        return max(0, (width - spacing * (count - 1)) / count)
    }
    private func rows(_ subviews: Subviews, width: CGFloat) -> [(indices: Range<Int>, height: CGFloat)] {
        let count = columns(width), cell = ProposedViewSize(width: cellWidth(width), height: nil)
        return stride(from: 0, to: subviews.count, by: count).map { start in
            let indices = start..<min(start + count, subviews.count)
            return (indices, indices.map { subviews[$0].sizeThatFits(cell).height }.max() ?? 0)
        }
    }
}
#endif

/// A downloaded episode's mark on a short episode chip.
struct DownloadedBadge: View {
    var body: some View {
        Image(systemName: "arrow.down.circle.fill")
            .font(.system(size: DownloadMetrics.thumb > 60 ? 22 : 12, weight: .semibold))
            .foregroundStyle(Brand.onAccent, Brand.accent)
            .offset(x: 4, y: -4)
            .accessibilityLabel(L10n.text("Cached"))
    }
}

/// A download's state beside an episode name: downloaded, progress, waiting or failed.
struct DownloadState: View {
    let status: DownloadItem.Status
    let fraction: Double
    init(item: DownloadItem) { status = item.status; fraction = item.fraction }
    init(status: DownloadItem.Status, fraction: Double) { self.status = status; self.fraction = fraction }
    static var size: CGFloat { DownloadMetrics.thumb > 60 ? 24 : 13 }
    var body: some View {
        let size = Self.size
        Group {
            switch status {
            case .completed:
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Brand.accent).accessibilityLabel(L10n.text("Cached"))
            case .failed:
                Image(systemName: "exclamationmark.circle").foregroundStyle(Brand.rose).accessibilityLabel(L10n.text("Caching failed"))
            case .downloading, .finishing:
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2)
                    Circle().trim(from: 0, to: max(0.03, fraction)).stroke(Brand.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: size, height: size)
                .accessibilityLabel(L10n.text("Caching"))
            case .queued, .paused:
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary).accessibilityLabel(L10n.text("In Queue"))
            }
        }
        .font(.system(size: size))
        .animation(.smooth, value: fraction)
    }
}

/// Picks episodes of the current line to download.
struct DownloadPicker: View {
    let video: Video
    let site: Site
    let flag: String
    let episodes: [Episode]
    var added: (Int) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    #if !os(tvOS)
    /// Select Range (#9799): the first episode's number and how many from there.
    @State private var asksRange = false
    @State private var rangeStart = ""
    @State private var rangeCount = ""
    #endif
    private var library: DownloadLibrary { .shared }
    private func source(_ episode: Episode) -> DownloadSource { DownloadSource(site: site, videoID: video.id, episode: episode) }
    private var available: [Episode] { episodes.filter { library.item(for: source($0)).map { $0.status == .failed } ?? true } }
    #if os(macOS)
    /// The checklist's natural height, so the sheet fits a few episodes instead of a fixed, mostly empty box.
    @State private var listHeight: CGFloat = 0
    var body: some View { macBody.task { await library.measure() }.modifier(rangePrompt) }
    #else
    #if os(iOS)
    var body: some View { regularBody.modifier(rangePrompt) }
    #else
    var body: some View { regularBody }
    #endif

    private var regularBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).frame(width: DownloadMetrics.thumb * 1.2)
                    .overlay { PosterImage(url: video.poster, headers: video.posterHeaders) }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Cache Episodes")).font(.title2.weight(.bold))
                    Text(video.displayName).font(.headline).lineLimit(2)
                    if !flag.isEmpty { Text(SourceLabel(flag).text).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                let all = !available.isEmpty && available.allSatisfy { selection.contains($0.id) }
                Button { selection = all ? [] : Set(available.map(\.id)) } label: {
                    Label(L10n.text(all ? "Deselect All" : "Select All"), systemImage: all ? "circle" : "checkmark.circle")
                }
                .controlButton().disabled(available.isEmpty)
                #if os(iOS)
                if offersRange { rangeButton.controlButton() }
                #endif
                Spacer(minLength: 8)
                if let free = library.usage.available {
                    Text(L10n.text("%@ free", DownloadFormat.size(free))).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .tvFocusSection()
            ScrollView {
                // One column of glass rows on the TV, as in the danmaku list; a compact grid elsewhere.
                LazyVGrid(columns: Self.columns, spacing: DownloadMetrics.thumb > 60 ? 4 : 8) {
                    ForEach(episodes) { episode in row(episode) }
                }
                .padding(.vertical, 4)
                .glassRowInsets()
            }
            #if os(tvOS)
            // Let the insets reach into the page margin, so the rows' glass lines up with the header.
            .padding(.horizontal, -40)
            #endif
            .tvFocusSection()
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button(L10n.text("Cancel")) { dismiss() }.controlButton()
                downloadButton
            }
            // A full-width focus section: the buttons sit at the right, out of line with most episodes,
            // and the remote only finds them moving down when the whole row takes focus.
            .tvFocusSection()
        }
        .padding(DownloadMetrics.thumb > 60 ? 60 : 22)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(maxWidth: 1300).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Backdrop() }
        #endif
        .task { await library.measure() }
    }
    #endif

    #if !os(tvOS)
    /// A list short enough to tick needs no range.
    private var offersRange: Bool { available.count > 10 }

    private var rangeButton: some View {
        Button { asksRange = true } label: { Text(L10n.text("Select Range…")).lineLimit(1) }
            .accessibilityIdentifier("download.range")
    }

    private var rangePrompt: EpisodeRangePrompt {
        EpisodeRangePrompt(isPresented: $asksRange, start: $rangeStart, count: $rangeCount, byNumber: EpisodeRange.goesByNumber(episodes.map(\.name))) { first, count in
            // Added to what is ticked already; the ones cached or in the queue are passed over.
            let offered = Set(available.map(\.id))
            let picked = EpisodeRange.indices(in: episodes.map(\.name), from: first, count: count).map { episodes[$0].id }
            selection.formUnion(picked.filter(offered.contains))
        }
    }
    #endif

    private var downloadButton: some View {
        Button {
            let chosen = episodes.filter { selection.contains($0.id) }
            for episode in chosen { library.download(source(episode), title: video.name, poster: video.poster, posterHeaders: video.posterHeaders) }
            added(chosen.count)
            dismiss()
        } label: {
            Label(selection.isEmpty ? L10n.text("Cache") : L10n.text("Cache %lld", selection.count), systemImage: "arrow.down.circle.fill")
        }
        .controlButton(prominent: true).disabled(selection.isEmpty)
    }

    #if os(macOS)
    /// A compact header, the episodes as a checklist that grows with them up to a scrolling height, and a footer
    /// with Select All beside Cancel and Download (Esc and Return).
    private var macBody: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).frame(width: 44)
                    .overlay { PosterImage(url: video.poster, headers: video.posterHeaders) }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.1)) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("Cache Episodes")).font(.title3.weight(.semibold))
                    Text(video.displayName).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(macSubtitle).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            ScrollView {
                macChecklist
                    .padding(16)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(listHeight, 56), 380))
            Divider()
            HStack(spacing: 10) {
                Toggle(L10n.text("Select All"), isOn: Binding(
                    get: { !available.isEmpty && available.allSatisfy { selection.contains($0.id) } },
                    set: { selection = $0 ? Set(available.map(\.id)) : [] }))
                .toggleStyle(.checkbox)
                .disabled(available.isEmpty)
                if offersRange { rangeButton.controlButton() }
                if let free = library.usage.available {
                    Text(L10n.text("%@ free", DownloadFormat.size(free))).font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                        .lineLimit(1).fixedSize()
                }
                Spacer(minLength: 12)
                // Liquid Glass, as the sheet's own surface is.
                Button(L10n.text("Cancel")) { dismiss() }.controlButton().keyboardShortcut(.cancelAction)
                downloadButton.keyboardShortcut(.defaultAction)
            }
            .environment(\.glassControls, true)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 540)
    }

    /// The line's name and how many episodes it has.
    private var macSubtitle: String {
        let count = episodes.count == 1 ? L10n.text("1 episode") : L10n.text("%lld episodes", episodes.count)
        return flag.isEmpty ? count : SourceLabel(flag).text + " · " + count
    }

    /// Short names (第1集, EP01) as a grid of chips; long ones (a film's full title) as a list, one per row.
    @ViewBuilder private var macChecklist: some View {
        if episodes.allSatisfy({ $0.name.count <= 10 }) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                ForEach(episodes) { episode in macChip(episode) }
            }
        } else {
            VStack(spacing: 0) {
                ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                    if index > 0 { Divider().padding(.leading, 40) }
                    macRow(episode)
                }
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06)) }
        }
    }

    private func macRow(_ episode: Episode) -> some View {
        let existing = library.item(for: source(episode))
        let locked = existing.map { $0.status != .failed } ?? false
        let selected = selection.contains(episode.id)
        return Button { toggle(episode) } label: {
            HStack(spacing: 10) {
                checkmark(selected: selected, locked: locked)
                Text(episode.name).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(locked ? .secondary : .primary)
                Spacer(minLength: 8)
                if let existing, locked { stateLabel(existing) }
            }
            .padding(.horizontal, 12).frame(minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .help(episode.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func macChip(_ episode: Episode) -> some View {
        let existing = library.item(for: source(episode))
        let locked = existing.map { $0.status != .failed } ?? false
        let selected = selection.contains(episode.id)
        return Button { toggle(episode) } label: {
            HStack(spacing: 6) {
                checkmark(selected: selected, locked: locked)
                Text(episode.name).lineLimit(1).foregroundStyle(locked ? .secondary : .primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(selected ? Brand.accent.opacity(0.16) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Brand.accent.opacity(0.5) : Color.primary.opacity(0.06))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .help(existing.flatMap { locked ? ($0.status == .completed ? L10n.text("Cached") : L10n.text("In Queue")) : nil } ?? episode.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Downloaded or queued episodes show the download mark instead of a box to tick.
    private func checkmark(selected: Bool, locked: Bool) -> some View {
        Image(systemName: locked ? "arrow.down.circle.fill" : selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 15))
            .foregroundStyle(locked ? AnyShapeStyle(.tertiary) : selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.tertiary))
            .frame(width: 18)
    }

    private func stateLabel(_ item: DownloadItem) -> some View {
        Text(item.status == .completed ? L10n.text("Cached") : L10n.text("In Queue"))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
    }

    private func toggle(_ episode: Episode) {
        if selection.contains(episode.id) { selection.remove(episode.id) } else { selection.insert(episode.id) }
    }
    #endif

    private static var columns: [GridItem] {
        #if os(tvOS)
        [GridItem(.flexible())]
        #else
        [GridItem(.adaptive(minimum: 220), spacing: 8)]
        #endif
    }

    private func row(_ episode: Episode) -> some View {
        let existing = library.item(for: source(episode))
        let locked = existing.map { $0.status != .failed } ?? false
        let selected = selection.contains(episode.id)
        return Button {
            if selected { selection.remove(episode.id) } else { selection.insert(episode.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: locked ? "checkmark.circle.fill" : selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(locked ? AnyShapeStyle(.tertiary) : selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
                // #6816: a netdisk name starts with its size and ends with the episode (… Item 1). Tail truncation
                // kept the size but cut the episode off, so every row read the same "… Item n...". Truncate in the
                // middle, as the Mac row does: the tail that tells episodes apart stays visible, and so does the size.
                Text(episode.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let existing, locked {
                    Text(existing.status == .completed ? L10n.text("Cached") : L10n.text("In Queue")).font(.caption).foregroundStyle(.secondary)
                }
            }
            #if !os(tvOS)
            .padding(.horizontal, 10).frame(minHeight: 36)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            #if !os(tvOS)
            .background(Color.primary.opacity(selected ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            #endif
            .contentShape(Rectangle())
        }
        .glassRow()
        .disabled(locked)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

#if !os(tvOS)
/// Asks which episodes to tick: from which one, and how many (#9799).
private struct EpisodeRangePrompt: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var start: String
    @Binding var count: String
    /// Off when the names give no sure episode numbers: the prompt then says it counts down the list.
    let byNumber: Bool
    let pick: (Int, Int) -> Void

    private static func number(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil }
    }

    func body(content: Content) -> some View {
        content.alert(L10n.text("Select Range…"), isPresented: $isPresented) {
            TextField(L10n.text("First episode, such as 1"), text: $start)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            TextField(L10n.text("How many episodes, such as 20"), text: $count)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Select")) {
                if let first = Self.number(start), let total = Self.number(count) { pick(first, total) }
            }
            .disabled(Self.number(start) == nil || Self.number(count) == nil)
        } message: {
            if !byNumber {
                Text(L10n.text("The names here don't give sure episode numbers, so this counts down the list: 1 is the first one shown."))
            }
        }
    }
}
#endif

extension View {
    /// A sheet, or on tvOS a full-screen page: tvOS sheets are small and let the page show through.
    @ViewBuilder func downloadPicker<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(tvOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }
}

/// Downloads keep going after the app leaves the screen. On iOS 26 and later a continued-processing task keeps
/// them running until the queue is empty (see `ContinuedDownloads`). Otherwise, or when the system ends that task,
/// they get the usual short grace period, then stop and resume when the app returns. Novel chapter caching
/// counts as work here too: it used to be the one download the app leaving the screen simply froze, however
/// long the whole book still had to go.
@MainActor enum DownloadsLifecycle {
    #if !os(macOS)
    private static var task: UIBackgroundTaskIdentifier = .invalid
    static func install() {
        #if os(iOS)
        DownloadLibrary.shared.onStart = { started() }
        MusicDownloadLibrary.shared.onStart = { started() }
        ComicDownloadLibrary.shared.onStart = { started() }
        #endif
    }
    static func enteredBackground() {
        guard hasWork, task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "Downloads") {
            if !continuing { suspend() }
            end()
        }
    }
    static func becameActive() {
        end()
        DownloadLibrary.shared.wake()
        MusicDownloadLibrary.shared.wake()
        #if os(iOS)
        ComicDownloadLibrary.shared.wake()
        #endif
        started()
    }
    static var hasWork: Bool {
        if DownloadLibrary.shared.items.contains(where: \.isActive) || MusicDownloadLibrary.shared.items.contains(where: \.isActive) { return true }
        #if os(iOS)
        if ComicDownloadLibrary.shared.items.contains(where: \.isActive) { return true }
        #endif
        if !NovelStore.shared.cachingWork.isEmpty { return true }
        return false
    }
    private static func suspend() {
        DownloadLibrary.shared.suspend()
        MusicDownloadLibrary.shared.suspend()
        #if os(iOS)
        ComicDownloadLibrary.shared.suspend()
        #endif
        // Novel caching has nothing to suspend: its tasks freeze with the app and carry on when it
        // returns, and the chapters already fetched are on disk either way.
    }
    private static func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
    /// A download started or the app came back: ask for a continued-processing task while the app is open.
    static func started() {
        #if os(iOS)
        if #available(iOS 26.0, *) { ContinuedDownloads.begin() }
        #endif
    }
    private static var continuing: Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) { return ContinuedDownloads.isRunning }
        #endif
        return false
    }
    /// The continued-processing task ended: the queue emptied, or the system (or the person, from its progress)
    /// stopped it. Off screen, stop as the grace period's end would; the downloads carry on when the app returns.
    /// Stopped while the app is in front (or just under Notification Center), it can only be the person pressing
    /// Stop: pause everything, as Pause All does, so the next download or the return to the app doesn't start
    /// them again (#947).
    static func continuedEnded(expired: Bool) {
        let state = UIApplication.shared.applicationState
        if expired, state != .background {
            Diagnostics.shared.record(.info, "download", "continued task stopped in front: pausing downloads")
            DownloadLibrary.shared.pauseAll()
            MusicDownloadLibrary.shared.pauseAll()
            #if os(iOS)
            ComicDownloadLibrary.shared.pauseAll()
            #endif
            NovelStore.shared.cancelAllCaching()
        }
        guard state != .active else { return }
        if expired, state == .background { suspend() }
        end()
    }
    #endif
}

#if os(iOS)
/// iOS 26 lets an app keep work a person started running in the background, as a continued-processing task whose
/// progress the system shows on the Lock Screen and in the Dynamic Island. The task can only be asked for while the
/// app is open, so it starts with the first download and follows every download (videos, songs, comics and
/// novel chapters) until the queue is empty. When the system ends it early, the downloads stop as before and
/// carry on when the app comes back.
@available(iOS 26.0, *)
@MainActor enum ContinuedDownloads {
    private static var task: BGContinuedProcessingTask?
    /// When a request was submitted and its task hasn't started yet.
    private static var submitted: Date?
    /// Downloads this task has followed, for its progress: finished, paused or removed ones count as done.
    private static var followed: Set<String> = []
    private static var subtitle = ""
    private static var follower: Task<Void, Never>?

    static var isRunning: Bool { task != nil }

    static func begin() {
        guard task == nil, submitted.map({ Date().timeIntervalSince($0) > 10 }) ?? true,
              UIApplication.shared.applicationState == .active, requested, let name = current() else { return }
        let identifier = "\(Bundle.main.bundleIdentifier ?? "com.tvbox.yingxia").downloads.\(UUID().uuidString)"
        // Each request has its own identifier, registered just before it is submitted (allowed for this kind of task).
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { run(task) }
        }
        guard registered else {
            Diagnostics.shared.record(.warning, "download", "continued task not permitted")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: L10n.text("Caching"), subtitle: name)
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            submitted = Date()
        } catch {
            Diagnostics.shared.record(.warning, "download", "continued task refused \(error)")
        }
    }

    private static func run(_ started: BGTask) {
        submitted = nil
        guard let started = started as? BGContinuedProcessingTask else { started.setTaskCompleted(success: false); return }
        guard task == nil, let name = current() else { started.setTaskCompleted(success: true); return }
        task = started
        followed = []
        subtitle = name
        started.expirationHandler = { Task { @MainActor in expire() } }
        Diagnostics.shared.record(.info, "download", "continued task started")
        follower = Task {
            while !Task.isCancelled, follow() {
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Reports progress; false, after ending the task, once nothing is left to download.
    private static func follow() -> Bool {
        guard let task else { return false }
        var fractions: [String: Double] = [:]
        for item in DownloadLibrary.shared.items where item.status == .queued || item.isActive { fractions["v" + item.id] = item.fraction }
        for item in MusicDownloadLibrary.shared.items where item.status == .queued || item.isActive { fractions["m" + item.id] = item.fraction }
        for item in ComicDownloadLibrary.shared.items where item.status == .queued || item.isActive { fractions["c" + item.id] = item.fraction }
        for entry in NovelStore.shared.cachingWork { fractions[entry.id] = entry.work.fraction }
        guard !fractions.isEmpty else {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            finish(success: true)
            DownloadsLifecycle.continuedEnded(expired: false)
            return false
        }
        followed.formUnion(fractions.keys)
        let done = followed.reduce(0.0) { $0 + (fractions[$1] ?? 1) }
        task.progress.totalUnitCount = Int64(followed.count) * 1000
        task.progress.completedUnitCount = Int64(done * 1000)
        if let name = current(), name != subtitle {
            subtitle = name
            task.updateTitle(L10n.text("Caching"), subtitle: name)
        }
        return true
    }

    private static func expire() {
        guard task != nil else { return }
        Diagnostics.shared.record(.info, "download", "continued task expired")
        finish(success: false)
        DownloadsLifecycle.continuedEnded(expired: true)
    }

    private static func finish(success: Bool) {
        follower?.cancel(); follower = nil
        task?.setTaskCompleted(success: success)
        task = nil
    }

    /// Something a person asked for is running or waiting, not only a comic's next chapter cached while reading.
    private static var requested: Bool {
        let comics = ComicDownloadLibrary.shared
        return DownloadLibrary.shared.items.contains { $0.status == .queued || $0.isActive }
            || MusicDownloadLibrary.shared.items.contains { $0.status == .queued || $0.isActive }
            || comics.items.contains { ($0.status == .queued || $0.isActive) && !comics.automatic.contains($0.id) }
            || !NovelStore.shared.cachingWork.isEmpty
    }

    /// The download running now (else the next one waiting), as the progress names it.
    private static func current() -> String? {
        let videos = DownloadLibrary.shared.items, songs = MusicDownloadLibrary.shared.items
        if let item = videos.first(where: \.isActive) ?? videos.first(where: { $0.status == .queued }) {
            return item.displayName
        }
        if let song = songs.first(where: \.isActive) ?? songs.first(where: { $0.status == .queued }) { return song.track.title }
        let comics = ComicDownloadLibrary.shared
        if let chapter = comics.items.first(where: \.isActive) ?? comics.items.first(where: { $0.status == .queued }) {
            return [comics.comic(id: chapter.comic)?.comic.title, chapter.chapter.isEmpty ? nil : chapter.title].compactMap { $0 }.joined(separator: " · ")
        }
        if let novel = NovelStore.shared.cachingWork.first, !novel.work.name.isEmpty { return novel.work.name }
        return nil
    }
}
#endif
