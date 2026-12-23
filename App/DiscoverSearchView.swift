import SwiftUI
import TVCore

/// Catalog search with a bottom input bar, persistent filters,
/// 30-point section headers, horizontal 136-point cards and circular people rails.
struct DiscoverSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    /// This sheet's own name, so that the topmost catalog search sheet presents the player (#1618).
    let token: UUID
    @State private var model = DiscoverSearchModel()
    @State private var path = NavigationPath()
    @State private var query = ""
    @State private var feed: TMDBCatalog.SearchFeed = .popular
    /// Opens with the filters the last search was left with, in this profile (#6173).
    @State private var filter: TMDBCatalog.Filter? = DiscoverSearchMemory.filter(in: Profiles.shared.currentDefaults)
    @State private var filterSection: DiscoverFilterSection?
    @State private var expanded: Set<TMDBCatalog.SearchKind> = []
    @State private var focused = false
    @State private var revision = 0
    #if os(iOS)
    /// How far a swipe from the left edge has drawn the search aside (#2610).
    @State private var swipeOffset: CGFloat = 0
    #endif
    private var keyword: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: DiscoverSearchRequest { .init(keyword: keyword, feed: feed, filter: filter, revision: revision) }
    private let sections: [DiscoverFilterSection] = [.type, .genres, .years, .sort, .platform, .language, .region, .keywords]

    /// A page this search pushed: the assistant's sparkles in its toolbar, as on any pushed page.
    @ViewBuilder private func pushed(_ page: some View) -> some View {
        #if os(tvOS)
        page
        #else
        page.assistantPushedPage()
        #endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { geometry in
                ZStack(alignment: .top) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if keyword.isEmpty && filter == nil && !model.history.isEmpty { history.padding(.bottom, 12) }
                            if model.loading && model.groups.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.top, 50) }
                            ForEach([TMDBCatalog.SearchKind.person, .movie, .tv], id: \.self) { kind in
                                if let group = model.groups[kind], group.count > 0 || (filter != nil && group.hasMore) { results(group, kind: kind, width: geometry.size.width) }
                            }
                            if model.isEmpty && !model.loading && !model.failed {
                                EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Results"), message: L10n.text("Try another title or change your filters."),
                                                 action: filter == nil ? nil : L10n.text("Reset Filters"), actionSymbol: "xmark") { filter = nil }
                                    .accessibilityIdentifier("discover.search.empty")
                            }
                            if model.failed { EmptyResults(symbol: "wifi.exclamationmark", title: L10n.text("Couldn't Load Results"), action: L10n.text("Try Again")) { revision += 1 } }
                        }.padding(.top, 4).padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                    #if os(iOS)
                    .scrollDismissesKeyboard(.interactively)
                    #endif
                    // A hard edge, as Global Search's header has: the title and filter chips are a tall bar with
                    // no backing of their own, and with all three sections answering, results scrolled under
                    // them and showed through (#7870).
                    #if os(tvOS)
                    .safeAreaInset(edge: .top, spacing: 0) { topChrome }
                    #else
                    .topBar(hardEdge: true) { topChrome }
                    #endif
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        // The search bar belongs to this root page, so an interactive pop reveals it with the page
                        // as soon as the swipe starts. Keep it hidden until the pop commits and the path is empty
                        // again, then fade it back in (#1723).
                        bottomChrome
                            .opacity(path.isEmpty ? 1 : 0)
                            .animation(.easeInOut(duration: 0.2), value: path.isEmpty)
                            .allowsHitTesting(path.isEmpty)
                    }
                    if let section = filterSection {
                        Color.clear.contentShape(Rectangle()).onTapGesture { filterSection = nil }
                            .padding(.top, 122)
                        DiscoverSearchFilters(filter: Binding(get: { filter ?? .init() }, set: { filter = $0 }), section: section) {
                            withAnimation(.easeInOut(duration: 0.2)) { filterSection = nil }
                        }
                            .frame(maxHeight: max(150, geometry.size.height - 190))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16).padding(.top, 132)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    }
                }.frame(width: geometry.size.width, height: geometry.size.height).clipShape(DiscoverSearchHorizontalClip())
            }
            .background { DiscoverSearchAtmosphere() }
            #if !os(macOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .routeDestinations()
            .navigationDestination(for: TMDBCatalog.Item.self) { pushed(DiscoverDetailView(item: $0)) }
            .navigationDestination(for: TMDBCatalog.SearchPerson.self) { pushed(DiscoverPersonView(id: $0.id, name: $0.name, profile: $0.profile)) }
        }
        .environment(\.openRoute, RouteOpener { path.append($0) })
        .tint(.primary)
        #if os(iOS)
        // The cover's own background is clear (`DiscoverSearchPresentation`), so the page under it shows while the
        // search is drawn aside; this one moves with the search.
        .background(Color(uiColor: .systemBackground))
        .offset(x: swipeOffset)
        .background {
            DiscoverSearchEdgeSwipe(canBegin: { path.isEmpty }, changed: { swipeOffset = max(0, $0) }, ended: edgeSwipeEnded)
        }
        #endif
        .task(id: request) { expanded.removeAll(); await model.load(request) }
        .onChange(of: path.count) { _, value in if value > 0 { focused = false; filterSection = nil } }
        .onChange(of: filter) { _, value in DiscoverSearchMemory.save(value, in: Profiles.shared.currentDefaults) }
        #if os(iOS)
        // The player over this sheet: the app's own cover is under the sheet, and a presentation from there
        // tears the sheet down, so the viewer lands back on the page under it (#1618). The topmost sheet
        // presents it, so a sheet opened from this one leaves the player alone.
        .fullScreenCover(item: Binding(get: { store.catalogSearchSheets.last == token ? store.playing.map(PlayerSlot.init) : nil },
                                         set: { if $0 == nil { store.playing = nil } })) {
            PlaybackView(channel: $0.channel).environment(store)
        }
        #endif
    }

    #if os(iOS)
    /// Let go far or fast enough, the search slides off to the right and closes; otherwise it springs back.
    private func edgeSwipeEnded(_ translation: CGFloat, _ velocity: CGFloat, _ width: CGFloat) {
        if velocity > 500 || (translation > width * 0.35 && velocity > -300) {
            withAnimation(.easeOut(duration: 0.2)) { swipeOffset = width } completion: { dismiss() }
        } else {
            withAnimation(.spring(duration: 0.3)) { swipeOffset = 0 }
        }
    }
    #endif

    private var topChrome: some View {
        VStack(spacing: 19) {
            ZStack {
                Text(L10n.text("Search")).font(.system(size: 17, weight: .semibold)).frame(height: 44).frame(maxWidth: .infinity)
                // An explicit back button in the top-right: the only way out used to be the Safari-styled
                // glyph at bottom-left, which readers mistook for "open in Safari" (#1734).
                #if os(iOS)
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .glassSurface(.regular, in: Circle())
                    }
                    .accessibilityLabel(L10n.text("Back"))
                    .accessibilityIdentifier("discover.search.back")
                }.padding(.horizontal, 16)
                #endif
            }
            ScrollView(.horizontal) {
                GlassGroup(spacing: 8) { HStack(spacing: 8) {
                    ForEach(sections, id: \.self) { section in
                        if section == .type {
                            Menu {
                                Button(L10n.text("Any")) { filter = nil; filterSection = nil }
                                ForEach([TMDBCatalog.SearchKind.movie, .tv], id: \.self) { kind in
                                    Button(kind.title) {
                                        var next = filter ?? .init()
                                        if next.kind != kind { next = .init(); next.kind = kind }
                                        filter = next; filterSection = nil; focused = false
                                    }
                                }
                            } label: { filterChip(section) }
                                .accessibilityIdentifier("discover.filter.section.type")
                        } else {
                            Button {
                                focused = false
                                withAnimation(.easeInOut(duration: 0.2)) { filterSection = filterSection == section ? nil : section }
                            } label: { filterChip(section) }
                                .accessibilityIdentifier("discover.filter.section.\(section.rawValue)")
                        }
                    }
                    if filter != nil {
                        Button { filter = nil; filterSection = nil } label: { Image(systemName: "xmark").frame(width: 38, height: 38).glassSurface(.regular, in: Circle()) }
                            .accessibilityLabel(L10n.text("Reset Filters")).accessibilityIdentifier("discover.search.resetFilters")
                    }
                } }.padding(.horizontal, 16)
            }.scrollIndicators(.hidden).scrollClipDisabled().frame(height: 38)
        }.padding(.top, 16).padding(.bottom, 5)
    }
    private func filterChip(_ section: DiscoverFilterSection) -> some View {
        FilterChipLabel(title: section.chipTitle(filter))
    }
    private var bottomChrome: some View {
        HStack(spacing: 8) {
            HStack(spacing: 12) {
                if filter == nil {
                    Menu {
                        ForEach(TMDBCatalog.SearchFeed.allCases, id: \.self) { value in
                            Button { feed = value } label: { if feed == value { Label(value.title, menuIcon: "checkmark") } else { Text(value.title) } }
                        }
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 23)).foregroundStyle(.secondary) }
                        .accessibilityLabel(L10n.text("Discover More")).accessibilityIdentifier("discover.search.feed")
                } else { Image(systemName: "magnifyingglass").font(.system(size: 19)).foregroundStyle(.secondary) }
                DiscoverSearchInput(text: $query, focused: $focused) { model.remember(keyword); focused = false }
                    .frame(height: 44)
                if focused && !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel(L10n.text("Clear")).accessibilityIdentifier("discover.search.clear")
                }
            }.padding(.horizontal, 18).frame(height: 48).glassSurface(.regular, in: Capsule())
            #if os(iOS)
            // Left to right across the search bar hides the keyboard (#2734): the list only
            // dismisses it on a vertical scroll, which is easy to trigger by accident. The bar
            // sits away from the screen edges, so this doesn't fight the interactive back swipe.
            // iPhone and iPad only: the view is built for Apple TV and the Mac too, and tvOS has no DragGesture.
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onEnded { value in
                        if value.translation.width > 40, abs(value.translation.width) > abs(value.translation.height) {
                            focused = false
                        }
                    }
            )
            #endif
            if focused || filter != nil {
                Button {
                    if focused { focused = false } else { filter = nil; filterSection = nil }
                } label: { Image(systemName: "xmark").font(.system(size: 23)).frame(width: 48, height: 48).glassSurface(.regular, in: Circle()) }
                    .accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("discover.search.cancel")
            }
        }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 10)
    }
    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text("Recent Searches")).font(.system(size: 16, weight: .semibold)); Spacer()
                Button { model.clearHistory() } label: { Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(.secondary) }
                    .accessibilityLabel(L10n.text("Clear Search History"))
            }.padding(.horizontal, 16)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(model.history, id: \.self) { text in
                        Button { query = text; focused = false } label: { Text(text).font(.system(size: 13)).padding(.horizontal, 14).frame(height: 34).glassSurface(.regular, in: Capsule()) }
                    }
                }.padding(.horizontal, 16)
            }.scrollIndicators(.hidden)
        }
    }
    @ViewBuilder private func results(_ group: DiscoverSearchGroup, kind: TMDBCatalog.SearchKind, width: CGFloat) -> some View {
        // Expanded rows remain direct lazy children, avoiding a tall nested stack that
        // repeatedly changes its estimated height during pagination.
        Section {
            if kind == .person {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(group.people) { person in
                            Button { model.remember(keyword); focused = false; path.append(person) } label: { DiscoverSearchPersonRow(person: person) }
                                .buttonStyle(.plain).accessibilityIdentifier("discover.search.person.\(person.id)")
                        }
                    }.padding(.horizontal, 16)
                }.scrollIndicators(.hidden).frame(height: 124).padding(.bottom, 12)
            } else if expanded.contains(kind) || filter != nil {
                ForEach(group.items, id: \.key) { item in titleButton(item).padding(.horizontal, 16).padding(.bottom, 10) }
                if group.hasMore {
                    Button { Task { await model.more(kind, request: request) } } label: {
                        Group { if group.loadingMore { ProgressView() } else { Text(L10n.text(group.failedMore ? "Try Again" : "Load More")) } }
                            .frame(maxWidth: .infinity).frame(height: 44)
                    }.disabled(group.loadingMore).accessibilityIdentifier("discover.search.more.\(kind.rawValue)")
                }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(group.items, id: \.key) { item in titleButton(item).frame(width: min(265.333, width - 32)) }
                    }.padding(.horizontal, 16)
                }.scrollIndicators(.hidden).frame(height: 136).padding(.bottom, 12)
            }
        } header: {
            Button {
                guard kind != .person, filter == nil else { return }
                // Replace the two lazy layouts together; animating their insertion/removal
                // cross-fades duplicate cards and repeatedly adjusts the scroll geometry.
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    focused = false
                    if expanded.contains(kind) { expanded.remove(kind) } else { expanded.insert(kind) }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(filter == nil ? kind.title : L10n.text("Filtered Results")).font(.system(size: 16, weight: .semibold))
                    if kind != .person && filter == nil {
                        Image(systemName: expanded.contains(kind) ? "rectangle.split.2x1" : "list.bullet")
                            .font(.system(size: 15, weight: .medium))
                    }
                    Spacer()
                }.frame(height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("discover.search.expand.\(kind.rawValue)")
                .padding(.horizontal, 16).padding(.bottom, 4)
        }
    }
    private func titleButton(_ item: TMDBCatalog.Item) -> some View {
        Button { model.remember(keyword); model.rememberOpened(item); focused = false; path.append(item) } label: { DiscoverSearchRow(item: item) }
            .buttonStyle(.plain).accessibilityIdentifier("discover.search.result.\(item.key)")
    }
}

struct DiscoverSearchRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: TMDBCatalog.Item
    var body: some View {
        HStack(spacing: 10) {
            PosterImage(url: item.poster).frame(width: 80, height: 120).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .bottomLeading) { AudienceCoverBadge(work: item.key, size: 16).padding(5) }
            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayName).font(.system(size: 17, weight: .bold)).lineLimit(1)
                Text(([L10n.text(item.mediaType == .tv ? "Series" : "Movies"), item.year.map(String.init), item.genreNames.isEmpty ? nil : item.genreNames.replacingOccurrences(of: " / ", with: " · ")]).compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                CatalogRatings(item: item, size: 14).frame(minHeight: 18)
                Text(item.overview.isEmpty ? " " : item.displayOverview).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2).lineSpacing(2)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
        }.padding(8).frame(height: 136)
            .background(.white.opacity(colorScheme == .dark ? 0.10 : 0.54), in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(colorScheme == .dark ? 0.07 : 0.45), lineWidth: 0.5) }
            .contentShape(RoundedRectangle(cornerRadius: 20))
    }
}
private struct DiscoverSearchPersonRow: View {
    let person: TMDBCatalog.SearchPerson
    var body: some View {
        VStack(spacing: 0) {
            PosterImage(url: person.profile, symbol: "person.fill").frame(width: 83, height: 83).clipShape(Circle())
            Text(ContentText.display(person.name)).font(.system(size: 13)).lineLimit(1).padding(.top, 8)
            Text(L10n.text(person.department == "Acting" ? "Actor" : person.department ?? "People"))
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 2)
        }.frame(width: 83)
    }
}
#if os(iOS)
/// A swipe from the screen's left edge that draws the catalog search aside and closes it, as the swipe back does on a
/// pushed page: the search is a full-screen cover, which has no swipe of its own, so the only way out was its Back
/// button or another tab (#2610). It sits on the window, so it gets a touch at the edge before the rows that scroll
/// sideways do, and starts only while this search is the topmost presentation (not under the player or a sheet) and at
/// its root page, where a pushed title has the system's own swipe back.
private struct DiscoverSearchEdgeSwipe: UIViewRepresentable {
    var canBegin: () -> Bool
    var changed: (CGFloat) -> Void
    var ended: (_ translation: CGFloat, _ velocity: CGFloat, _ width: CGFloat) -> Void

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) { coordinator.detach() }
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(self)
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: DiscoverSearchEdgeSwipe
        private weak var anchor: UIView?
        private var pan: UIScreenEdgePanGestureRecognizer?
        init(parent: DiscoverSearchEdgeSwipe) { self.parent = parent }

        func attach(_ anchor: UIView) {
            guard anchor.window !== pan?.view else { return }
            detach()
            guard let window = anchor.window else { return }
            let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.edges = .left
            pan.delegate = self
            pan.name = "discoverSearch.edgeSwipe"
            window.addGestureRecognizer(pan)
            self.pan = pan
            self.anchor = anchor
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let anchor, let window = anchor.window, touch.location(in: window).x < 40, parent.canBegin() else { return false }
            var top = window.rootViewController
            while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
            return top.map { anchor.isDescendant(of: $0.view) } ?? false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other !== pan
        }

        @objc private func handle(_ pan: UIScreenEdgePanGestureRecognizer) {
            guard let view = pan.view else { return }
            let translation = pan.translation(in: view).x
            switch pan.state {
            case .began, .changed: parent.changed(translation)
            case .ended: parent.ended(translation, pan.velocity(in: view).x, view.bounds.width)
            case .cancelled, .failed: parent.ended(0, 0, view.bounds.width)
            default: break
            }
        }
    }
}
#endif

/// Keep Duo's side display clear while allowing glass shadows through the vertical safe areas.
private struct DiscoverSearchHorizontalClip: Shape {
    func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX, y: rect.minY - 1000, width: rect.width, height: rect.height + 2000)) }
}
struct DiscoverSearchAtmosphere: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()
    var body: some View {
        GeometryReader { geometry in
            // A drift this slow needs no more than 15 frames a second, and soft-edged gradients look like the
            // blurred ellipses they replace: two full-screen blurs redrawn at the display's rate kept the GPU
            // busy for as long as the page was open (issue #368).
            TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { timeline in
                let shift = reduceMotion ? 0 : Self.shift(timeline.date.timeIntervalSince(started))
                ZStack {
                    (scheme == .dark ? Color(red: 0.22, green: 0.19, blue: 0.26) : Color(red: 0.96, green: 0.95, blue: 0.99))
                    Self.glow(Color(red: 0.60, green: 0.52, blue: 0.77).opacity(scheme == .dark ? 0.18 : 0.22),
                              width: geometry.size.width * 1.8, height: geometry.size.height * 0.95, blur: 90)
                        .offset(x: -90 + 160 * shift, y: -50 - 120 * shift)
                    Self.glow(Color(red: 1, green: 0.62, blue: 0.70).opacity(scheme == .dark ? 0.10 : 0.20),
                              width: geometry.size.width * 1.3, height: geometry.size.height * 0.8, blur: 100)
                        .offset(x: 90 - 190 * shift, y: 270 - 160 * shift)
                }
            }
        }.discoverFullBleed().allowsHitTesting(false)
    }

    /// An ellipse of this size as if blurred by `blur`: a gradient that falls off as a Gaussian blur does, from
    /// solid inside to clear three blur radii past the edge.
    private static func glow(_ color: Color, width: CGFloat, height: CGFloat, blur: CGFloat) -> some View {
        let half = min(width, height) / 2, reach = half + blur * 3
        let stops = (0...12).map { step in
            let location = Double(step) / 12
            // How far past the ellipse's edge this stop lies, in blur radii.
            let outside = (location * reach - half) / blur
            return Gradient.Stop(color: color.opacity(0.5 * erfc(outside / 2.squareRoot())), location: location)
        }
        return EllipticalGradient(stops: stops, center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
            // Drawn past the ellipse's frame, as the blur was, without changing the layout.
            .frame(width: width + blur * 6, height: height + blur * 6).frame(width: width, height: height)
    }

    /// 0 to 1 and back every 32 s, eased in and out as the 16 s `easeInOut` it replaces.
    private static func shift(_ elapsed: TimeInterval) -> CGFloat {
        let phase = elapsed.truncatingRemainder(dividingBy: 32) / 16
        let t = phase <= 1 ? phase : 2 - phase
        return t * t * (3 - 2 * t)
    }
}
struct DiscoverSearchRequest: Equatable {
    let keyword: String
    let feed: TMDBCatalog.SearchFeed
    let filter: TMDBCatalog.Filter?
    let revision: Int
}
struct DiscoverSearchGroup {
    var items: [TMDBCatalog.Item] = []
    var people: [TMDBCatalog.SearchPerson] = []
    var page = 0
    var totalPages = 0
    var loadingMore = false
    var failedMore = false
    var count: Int { items.count + people.count }
    var hasMore: Bool { page < totalPages }
}
@MainActor @Observable final class DiscoverSearchModel {
    var groups: [TMDBCatalog.SearchKind: DiscoverSearchGroup] = [:]
    var loading = false
    var failed = false
    var history: [String] = Profiles.shared.currentDefaults.stringArray(forKey: "discover.search.keywords") ?? []
    var opened: [TMDBCatalog.Item] = (Profiles.shared.currentDefaults.data(forKey: "discover.search.opened").flatMap { try? JSONDecoder().decode([TMDBCatalog.Item].self, from: $0) }) ?? []
    private var generation = 0
    var isEmpty: Bool { groups.values.allSatisfy { $0.count == 0 } }
    func load(_ request: DiscoverSearchRequest) async {
        generation += 1
        let token = generation
        loading = true; failed = false; groups = [:]
        guard request.filter?.isValid != false else { loading = false; return }
        do {
            if !request.keyword.isEmpty { try await Task.sleep(for: .milliseconds(350)) }
            try Task.checkCancellation()
            let kinds = request.filter.map { [$0.kind] } ?? TMDBCatalog.SearchKind.allCases
            await withTaskGroup(of: (TMDBCatalog.SearchKind, TMDBCatalog.SearchPage?).self) { group in
                for kind in kinds {
                    group.addTask {
                        do { return (kind, try await TMDBCatalog.search(query: request.keyword, kind: kind, feed: request.feed, filter: request.filter)) }
                        catch { return (kind, nil) }
                    }
                }
                for await (kind, page) in group {
                    guard token == generation, !Task.isCancelled else { continue }
                    if let page { groups[kind] = DiscoverSearchGroup(items: page.items, people: page.people, page: page.page, totalPages: page.totalPages) }
                    else { failed = true }
                }
            }
            guard token == generation, !Task.isCancelled else { return }
            loading = false
        } catch { /* A new input owns the state after cancellation. */ }
    }
    func more(_ kind: TMDBCatalog.SearchKind, request: DiscoverSearchRequest) async {
        guard var group = groups[kind], group.hasMore, !group.loadingMore else { return }
        let token = generation
        group.loadingMore = true; group.failedMore = false; groups[kind] = group
        do {
            let page = try await TMDBCatalog.search(query: request.keyword, kind: kind, page: group.page + 1, feed: request.feed, filter: request.filter)
            guard token == generation, !Task.isCancelled else { return }
            var titleKeys = Set(group.items.map(\.key)), peopleKeys = Set(group.people.map(\.id))
            group.items += page.items.filter { titleKeys.insert($0.key).inserted }
            group.people += page.people.filter { peopleKeys.insert($0.id).inserted }
            group.page = page.page; group.totalPages = page.totalPages; group.loadingMore = false; groups[kind] = group
        } catch {
            guard token == generation else { return }
            group.loadingMore = false; group.failedMore = true; groups[kind] = group
        }
    }
    // Incognito (#3021) keeps neither searches nor titles opened from them.
    func remember(_ keyword: String) {
        guard !keyword.isEmpty, Incognito.remembers else { return }
        history.removeAll { $0.caseInsensitiveCompare(keyword) == .orderedSame }; history.insert(String(keyword.prefix(100)), at: 0)
        history = Array(history.prefix(12)); Profiles.shared.currentDefaults.set(history, forKey: "discover.search.keywords")
    }
    func clearHistory() { history = []; Profiles.shared.currentDefaults.removeObject(forKey: "discover.search.keywords") }
    func rememberOpened(_ item: TMDBCatalog.Item) {
        guard Incognito.remembers else { return }
        opened.removeAll { $0.key == item.key }; opened.insert(item, at: 0); opened = Array(opened.prefix(12)); saveOpened()
    }
    func clearOpened() { opened = []; saveOpened() }
    func removeOpened(_ item: TMDBCatalog.Item) { opened.removeAll { $0.key == item.key }; saveOpened() }
    private func saveOpened() { Profiles.shared.currentDefaults.set(try? JSONEncoder().encode(opened), forKey: "discover.search.opened") }
}
#if os(macOS)
private struct DiscoverMacResultsGrid: View {
    let items: [TMDBCatalog.Item]
    let columns: [GridItem]
    let open: (TMDBCatalog.Item) -> Void
    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(items, id: \.key) { item in
                Button { open(item) } label: { DiscoverSearchRow(item: item) }
                    .buttonStyle(.plain).accessibilityIdentifier("discover.search.result.\(item.key)")
            }
        }
    }
}

/// The Mac's catalog search, a page in the window rather than the iPhone's full-screen sheet: the search field sits in
/// the toolbar, each filter opens in a popover, and results fill grids.
struct DiscoverMacSearchView: View {
    @Environment(\.openRoute) private var openRoute
    @State private var model = DiscoverSearchModel()
    @State private var query = ""
    @State private var searching = true
    @State private var feed: TMDBCatalog.SearchFeed = .popular
    /// Opens with the filters the last search was left with, in this profile (#6173).
    @State private var filter: TMDBCatalog.Filter? = DiscoverSearchMemory.filter(in: Profiles.shared.currentDefaults)
    @State private var filterSection: DiscoverFilterSection?
    @State private var expanded: Set<TMDBCatalog.SearchKind> = []
    @State private var revision = 0
    private var keyword: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: DiscoverSearchRequest { .init(keyword: keyword, feed: feed, filter: filter, revision: revision) }
    private let sections: [DiscoverFilterSection] = [.type, .genres, .years, .sort, .platform, .language, .region, .keywords]
    private let columns = [GridItem(.adaptive(minimum: 300, maximum: 460), spacing: 14)]
    /// Cards a section shows until See All.
    private let preview = 6

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                filters
                if keyword.isEmpty && filter == nil && !model.history.isEmpty { history }
                if model.loading && model.groups.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                ForEach([TMDBCatalog.SearchKind.person, .movie, .tv], id: \.self) { kind in
                    if let group = model.groups[kind], group.count > 0 || (filter != nil && group.hasMore) { results(group, kind: kind) }
                }
                if model.isEmpty && !model.loading && !model.failed {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Results"), message: L10n.text("Try another title or change your filters."),
                                     action: filter == nil ? nil : L10n.text("Reset Filters"), actionSymbol: "xmark") { filter = nil }
                        .accessibilityIdentifier("discover.search.empty")
                }
                if model.failed { EmptyResults(symbol: "wifi.exclamationmark", title: L10n.text("Couldn't Load Results"), action: L10n.text("Try Again")) { revision += 1 } }
            }
            .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 28)
        }
        .background { DiscoverSearchAtmosphere() }
        .navigationTitle(L10n.text("Search Catalog"))
        .pageSearchable(text: $query, isPresented: $searching, placement: .toolbar, prompt: L10n.text("Search"))
        .onSearchSubmit { model.remember(keyword) }
        .onChange(of: query) { _, value in if value.count > 100 { query = String(value.prefix(100)) } }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(TMDBCatalog.SearchFeed.allCases, id: \.self) { value in
                        Button { feed = value } label: { if feed == value { Label(value.title, menuIcon: "checkmark") } else { Text(value.title) } }
                    }
                } label: { Label(L10n.text("Discover More"), systemImage: "line.3.horizontal.decrease.circle") }
                    .disabled(filter != nil)
                    .accessibilityIdentifier("discover.search.feed")
            }
        }
        .task(id: request) { expanded.removeAll(); await model.load(request) }
        .onChange(of: filter) { _, value in DiscoverSearchMemory.save(value, in: Profiles.shared.currentDefaults) }
    }

    private var filters: some View {
        DiscoverChipFlow(spacing: 8) {
            ForEach(sections, id: \.self) { section in
                Button { filterSection = filterSection == section ? nil : section } label: { chip(section.chipTitle(filter), open: filterSection == section) }
                    .buttonStyle(.plain)
                    .popover(isPresented: Binding(get: { filterSection == section }, set: { if !$0, filterSection == section { filterSection = nil } }),
                             arrowEdge: .bottom) {
                        DiscoverSearchFilters(filter: Binding(get: { filter ?? .init() }, set: { filter = $0 }), section: section) { filterSection = nil }.frame(width: 360)
                    }
                    .accessibilityIdentifier("discover.filter.section.\(section.rawValue)")
            }
            if filter != nil {
                Button { filter = nil; filterSection = nil } label: {
                    Label(L10n.text("Reset Filters"), systemImage: "xmark").font(.system(size: 13)).padding(.horizontal, 12).frame(height: 30)
                        .contentShape(Capsule())
                }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityIdentifier("discover.search.resetFilters")
            }
        }
    }

    private func chip(_ title: String, open: Bool) -> some View {
        FilterChipLabel(title: title, open: open)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text("Recent Searches")).font(.title3.weight(.semibold))
                Spacer()
                Button { model.clearHistory() } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L10n.text("Clear Search History"))
            }
            DiscoverChipFlow(spacing: 8) {
                ForEach(model.history, id: \.self) { text in
                    Button { query = text } label: {
                        Text(text).font(.system(size: 13)).padding(.horizontal, 12).frame(height: 28)
                            .background(.primary.opacity(0.07), in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func results(_ group: DiscoverSearchGroup, kind: TMDBCatalog.SearchKind) -> some View {
        let all = expanded.contains(kind) || filter != nil
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(filter == nil ? kind.title : L10n.text("Filtered Results")).font(.title3.weight(.semibold))
                Spacer()
                if kind != .person, filter == nil, group.items.count > preview || group.hasMore {
                    Button(L10n.text(all ? "Show Less" : "See All")) {
                        if all { expanded.remove(kind) } else { expanded.insert(kind) }
                    }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityIdentifier("discover.search.expand.\(kind.rawValue)")
                }
            }
            if kind == .person {
                DiscoverRail(arrowCenter: 41.5) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(group.people) { person in
                            DiscoverButton { open(person) } label: { DiscoverSearchPersonRow(person: person) }
                                .buttonStyle(.plain).accessibilityIdentifier("discover.search.person.\(person.id)")
                        }
                    }
                }
            } else {
                DiscoverMacResultsGrid(items: all ? group.items : Array(group.items.prefix(preview)),
                                       columns: columns, open: open)
                if all, group.hasMore {
                    Button { Task { await model.more(kind, request: request) } } label: {
                        Group { if group.loadingMore { ProgressView().appControlSize(.small) } else { Text(L10n.text(group.failedMore ? "Try Again" : "Load More")) } }
                            .frame(maxWidth: .infinity).frame(height: 36)
                    }.disabled(group.loadingMore).accessibilityIdentifier("discover.search.more.\(kind.rawValue)")
                }
            }
        }
    }

    private func open(_ item: TMDBCatalog.Item) {
        model.remember(keyword); model.rememberOpened(item)
        openRoute?(Route { AnyView(DiscoverDetailView(item: item)) })
    }
    private func open(_ person: TMDBCatalog.SearchPerson) {
        model.remember(keyword)
        openRoute?(Route { AnyView(DiscoverPersonView(id: person.id, name: person.name, profile: person.profile)) })
    }
}

/// Chips in rows, wrapping when a row is full.
struct DiscoverChipFlow: SwiftUI.Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(proposal.width ?? .infinity, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, point) in rows(bounds.width, subviews).points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing; rowHeight = max(rowHeight, size.height); widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + rowHeight))
    }
}
#endif

extension TMDBCatalog.SearchKind {
    var title: String { L10n.text(self == .movie ? "Movies" : self == .tv ? "Catalog Series" : "People") }
}
extension TMDBCatalog.SearchFeed {
    var title: String { L10n.text(self == .day ? "Trending Today" : self == .week ? "Trending This Week" : "Popular") }
}

#if os(iOS)
import UIKit
/// Do not submit marked text while a Chinese/Japanese IME is still composing.
private struct DiscoverSearchInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let submit: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.font = .systemFont(ofSize: 17)
        field.textColor = .label
        field.tintColor = .label
        field.placeholder = L10n.text("Search")
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.accessibilityIdentifier = "discover.search.input"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.markedTextRange == nil && field.text != text { field.text = text }
        if !focused && field.isFirstResponder {
            field.window?.endEditing(true)
        } else if focused && !field.isFirstResponder {
            DispatchQueue.main.async { [weak field, weak coordinator = context.coordinator] in
                guard let field, let coordinator, coordinator.parent.focused, field.window != nil else { return }
                field.becomeFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: DiscoverSearchInput
        init(_ parent: DiscoverSearchInput) { self.parent = parent }
        @objc func changed(_ field: UITextField) {
            guard field.markedTextRange == nil else { return }
            parent.text = String((field.text ?? "").prefix(100))
        }
        func textFieldDidBeginEditing(_ field: UITextField) { if !parent.focused { parent.focused = true } }
        func textFieldDidEndEditing(_ field: UITextField) { changed(field); if parent.focused { parent.focused = false } }
        func textFieldShouldReturn(_ field: UITextField) -> Bool { changed(field); field.window?.endEditing(true); parent.submit(); return true }
    }
}
#else
private struct DiscoverSearchInput: View {
    @Binding var text: String
    @Binding var focused: Bool
    let submit: () -> Void
    @FocusState private var hasFocus: Bool
    var body: some View {
        TextField(L10n.text("Search"), text: $text)
            .font(.system(size: 16)).focused($hasFocus).autocorrectionDisabled().onSubmit(submit)
            .onChange(of: focused) { _, value in hasFocus = value }
            .onChange(of: hasFocus) { _, value in focused = value }
            .accessibilityIdentifier("discover.search.input")
    }
}
#endif
