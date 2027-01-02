#if os(iOS)
import SwiftUI
import TVCore

/// Watch Now or Explore as the layout project in use draws it (ScriptAssets/layouts/guide.md); the app's own page when it doesn't,
/// or when its script fails.
struct LayoutPage<Standard: View>: View {
    let page: LayoutProject.Page
    @ViewBuilder let standard: () -> Standard
    private var library: PlayerLayoutLibrary { .shared }

    var body: some View {
        if let project = library.project, let entry = project.pages[page], library.pageFailures[page] == nil, !library.standardPages.contains(page), !entry.standard, entry.draw == .views || RecapFilmView.isAvailable {
            LayoutPageScreen(page: page, project: project, entry: entry).id(library.revision)
        } else { standard() }
    }
}

private struct LayoutPageScreen: View {
    let page: LayoutProject.Page
    let project: LayoutProject
    let entry: LayoutProject.Entry
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var data: PageData
    @State private var searches = false

    init(page: LayoutProject.Page, project: LayoutProject, entry: LayoutProject.Entry) {
        self.page = page; self.project = project; self.entry = entry
        _data = State(initialValue: PageData(page))
    }

    var body: some View {
        LayoutBoard(page: page, project: project, entry: entry, data: data)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: search) { Label(L10n.text("Search"), toolbarIcon: "magnifyingglass").foregroundStyle(.primary) }.accessibilityLabel(L10n.text("Search"))
            }
            // Whatever the script draws, there is a way back to the app's own page.
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    // The editor the standard page's More carries (#11354): a layout-drawn page replaces that
                    // toolbar, and without this the rows can only be edited by switching back to standard.
                    if page == .watchNow {
                        Button(L10n.text("Edit Watch Now"), menuIcon: "slider.horizontal.3") {
                            openRoute?(Route(page: WatchNowEditor.self) { AnyView(WatchNowEditor()) })
                        }
                        .accessibilityIdentifier("layout.editWatchNow")
                    }
                    StandardLayoutButton(page: page)
                } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                .accessibilityIdentifier("layout.more")
            }
        }
        .modifier(DiscoverSearchPresentation(isPresented: $searches))
        .onAppear { data.connect(store, push: { openRoute?($0) }, search: search); fill() }
        .modifier(LayoutPageFeed(page: page, data: data))
        .onChange(of: store.continueWatching.map(\.updatedAt)) { fill() }
        .onChange(of: store.homeFavoriteCards.count) { fill() }
    }
    private func search() { if page == .explore { searches = true } else { store.openSearch(from: .home) } }
    private func fill() { if page == .watchNow { data.watchNow() } }
}

/// What a project draws a whole page with: views that scroll, or a 3D scene.
struct LayoutBoard: View {
    let page: LayoutProject.Page
    let project: LayoutProject
    let entry: LayoutProject.Entry
    let data: PageData
    /// What the page is about: its cover stands there until the scene is ready.
    var about: PageData.Title?
    /// Where the scene has the book when a reader opens: the reader grows out of it and shrinks back into it.
    var book: CoverZoom?
    @Environment(\.colorScheme) private var scheme
    @State private var ready = false
    @State private var shown = false
    /// ThreeRT runs one page at a time: this one only while it is on screen.
    @State private var onScreen = false
    @State private var night: Bool?
    @State private var starts = 0
    @State private var stage = LayoutStage()
    @State private var runner = LayoutRunner()

    var body: some View {
        Group {
            if entry.draw == .views {
                ScrollView {
                    LayoutBlocks(page: page, project: project, data: data, runner: runner, ownsPage: true, stage: stage.file(project, page) == nil ? nil : stage)
                        .modifier(LayoutScene(project: project, page: page, data: data, stage: stage))
                }.scrollIndicators(.hidden)
                    .background { ZStack { Backdrop(); LayoutBlocks.background(runner, data, project) }.ignoresSafeArea() }
            } else {
                GeometryReader { room in
                    ZStack {
                        // Under the scene until that has come in over it.
                        if !shown, let about, about.poster != nil { LayoutCover(title: about, top: room.safeAreaInsets.top) }
                        if onScreen {
                            PageScene(project: project, entry: entry.file, source: data, dark: scheme == .dark, safe: room.safeAreaInsets, freed: { ready = false; shown = false; Task { await PageSceneTrial.over(); starts += 1 } }, night: { night = $0 },
                                      ready: { if Self.isHandingOver { ready = true; shown = true; Self.lift() } else { withAnimation(.easeOut(duration: 0.3)) { ready = true } completion: { shown = ready } } }, failed: { PlayerLayoutLibrary.shared.failed(page, $0) })
                                .id(starts).opacity(ready ? 1 : 0)
                        }
                        if !ready, about?.poster == nil { ProgressView() }
                        if let book {
                            let spot = Self.spot(room.size, top: room.safeAreaInsets.top, whole: room.size.height + room.safeAreaInsets.top + room.safeAreaInsets.bottom)
                            Color.clear.frame(width: spot.width, height: spot.height).zoomCover(cornerRadius: 6).environment(\.coverZoom, book)
                                .position(x: spot.midX, y: spot.midY).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    // An iPad's sidebar lies over the page's left side: the scene stands beside it, not under it (#11862).
                    .ignoresSafeArea(edges: UIDevice.current.userInterfaceIdiom == .pad ? .vertical : .all)
                }
                .background { Backdrop().ignoresSafeArea() }
            }
        }
        .barsColorScheme(night.map { $0 ? .dark : .light })
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false; ready = false; shown = false }
    }

    /// The cover of a book standing on its page; a shelf's book flies there (shared/title.js, shared/shelf.js).
    static func spot(_ size: CGSize, top: CGFloat, whole: CGFloat) -> CGRect {
        let hero = min(400, whole * 0.42) - 34, height = hero * 0.78, width = height / 1.43
        return CGRect(x: (size.width - width) / 2, y: top + 6 + (hero - height) / 2, width: width, height: height)
    }
    /// What the screen showed, over the page that opens until its scene is ready: the shelf's book already stands where the page has it.
    @MainActor private static var veil: UIView?
    @MainActor static var isHandingOver: Bool { veil != nil }
    @MainActor static func handOver(_ open: () -> Void) {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        lift(at: 0)
        if let window, let view = window.snapshotView(afterScreenUpdates: false) {
            view.isUserInteractionEnabled = false; window.addSubview(view); veil = view
            // A page that never gets ready is seen as it is.
            Task { [weak view] in try? await Task.sleep(for: .seconds(1.5)); if let view, view === veil { lift() } }
        }
        var still = Transaction(); still.disablesAnimations = true
        withTransaction(still, open)
    }
    /// Opens `page` when what a tap on the shelf waits for takes longer than a moment: an empty room looks stuck. Whether it did.
    @MainActor static func late(_ page: @escaping @MainActor () -> Void) -> Task<Bool, Never> {
        Task { do { try await Task.sleep(for: .seconds(0.7)) } catch { return false }; page(); return true }
    }
    @MainActor private static func lift(at seconds: Double = 0.25) {
        guard let view = veil else { return }
        veil = nil
        UIView.animate(withDuration: seconds, animations: { view.alpha = 0 }, completion: { _ in view.removeFromSuperview() })
    }

    /// The page of the project in use that can be drawn here and now; not one that keeps the app's own (`LayoutSections`).
    static func entry(_ page: LayoutProject.Page) -> (LayoutProject, LayoutProject.Entry)? {
        guard let project = PlayerLayoutLibrary.shared.drawn(page), let entry = project.pages[page], !entry.standard, entry.draw == .views || RecapFilmView.isAvailable else { return nil }
        return (project, entry)
    }
    static func draws(_ page: LayoutProject.Page) -> Bool { entry(page) != nil }
}

extension PlayerLayoutLibrary {
    /// The project in use, when its own views take the place of this page's.
    func redraws(_ page: LayoutProject.Page) -> LayoutProject? { drawing(page).flatMap { $0.pages[page]?.standard == true ? nil : $0 } }
}

/// The cover of a book in the light of its colours, about where a scene has the book.
private struct LayoutCover: View {
    let title: PageData.Title
    let top: CGFloat
    @State private var cover: UIImage?
    var body: some View {
        GeometryReader { room in
            if let cover {
                let spot = LayoutBoard.spot(room.size, top: top, whole: room.size.height)
                Image(uiImage: cover).resizable().scaledToFill().frame(width: room.size.width, height: room.size.height).blur(radius: 70, opaque: true).overlay(.black.opacity(0.25)).clipped()
                Image(uiImage: cover).resizable().scaledToFit().frame(height: spot.height).clipShape(.rect(cornerRadius: 5)).shadow(color: .black.opacity(0.4), radius: 14, y: 10)
                    .position(x: room.size.width / 2, y: spot.midY)
            }
        }
        .accessibilityHidden(true)
        .task(id: title.poster) {
            guard let poster = title.poster else { return }
            let data = if let comic = title.comic { try? await MangaImages.shared.data(source: comic, url: poster.absoluteString, kind: .cover) } else { try? await PosterFile.load(poster, headers: title.headers).data }
            guard let data, let image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 480, height: 720)) else { return }
            cover = image
        }
    }
}

/// The way back to the app's own page, for the menus of pages that have one: this page alone, the
/// project's other pages keep their layout (#11666). Once standard, the same menu brings it back.
struct StandardLayoutButton: View {
    let page: LayoutProject.Page
    var body: some View {
        let library = PlayerLayoutLibrary.shared
        if LayoutBoard.draws(page) || LayoutSections<EmptyView>.arranges(page) {
            Button { library.useStandard(page) } label: { Label(L10n.text("Use Standard Layout"), menuIcon: "arrow.counterclockwise") }.accessibilityIdentifier("layout.standard")
        } else if library.standardPages.contains(page), library.project?.pages[page] != nil {
            Button { library.useLayout(page) } label: { Label(L10n.text("Use This Layout"), menuIcon: "arrow.clockwise") }.accessibilityIdentifier("layout.use")
        }
    }
}

/// A bookshelf as the project draws it, else `standard`.
struct LayoutShelf<Standard: View>: View {
    let page: LayoutProject.Page
    let volumes: [PageData.Volume]
    let filter: String?
    let does: [String: () -> Void]
    let book: CoverZoom
    /// A reader is open over the page.
    let away: Bool
    @ViewBuilder let standard: () -> Standard
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var data: PageData
    init(page: LayoutProject.Page, volumes: [PageData.Volume], filter: String?, does: [String: () -> Void], book: CoverZoom, away: Bool, @ViewBuilder standard: @escaping () -> Standard) {
        self.page = page; self.volumes = volumes; self.filter = filter; self.does = does; self.book = book; self.away = away; self.standard = standard
        _data = State(initialValue: PageData(page))
    }
    private struct Shown: Equatable { let volumes: [PageData.Volume], filter: String?, away: Bool }
    var body: some View {
        if let (project, entry) = LayoutBoard.entry(page) {
            LayoutBoard(page: page, project: project, entry: entry, data: data, book: book).id(PlayerLayoutLibrary.shared.revision)
                .onAppear { data.connect(store, push: { openRoute?($0) }, search: {}); data.does = does }
                .onChange(of: Shown(volumes: volumes, filter: filter, away: away), initial: true) { _, now in data.does = does; data.shelf(now.volumes, filter: now.filter, away: now.away) }
        } else { LayoutSections(page: page, sections: ["shelf"], fills: true, part: { name, _ in name == "shelf" ? AnyView(standard()) : nil }, standard: standard) }
    }
}

/// A page about one thing drawn whole as a 3D scene, else `standard`, which has the project's views where it gives some.
struct LayoutWhole<Standard: View>: View {
    private struct Content: Equatable { let title: PageData.Title, items: [PageData.Row], related: [PageData.Volume], wide: Bool, away: Bool }
    let page: LayoutProject.Page
    private let content: () -> Content
    let more: (Int) -> [PageData.Row]
    let open: (Int) -> Void
    let does: [String: () -> Void]
    /// The app's own page for now: it can do something the scene can't, such as choosing chapters.
    let gives: Bool
    let book: CoverZoom
    @ViewBuilder let standard: () -> Standard
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var data: PageData

    init(page: LayoutProject.Page, gives: Bool = false, book: CoverZoom, away: Bool, title: @autoclosure @escaping () -> PageData.Title, items: @autoclosure @escaping () -> [PageData.Row], related: @autoclosure @escaping () -> [PageData.Volume] = [], wide: Bool = false,
         more: @escaping (Int) -> [PageData.Row], open: @escaping (Int) -> Void, does: [String: () -> Void], @ViewBuilder standard: @escaping () -> Standard) {
        self.page = page; self.gives = gives; self.book = book; self.more = more; self.open = open; self.does = does; self.standard = standard
        content = { Content(title: title(), items: items(), related: related(), wide: wide, away: away) }
        _data = State(initialValue: PageData(page))
    }
    var body: some View {
        if !gives, let (project, entry) = LayoutBoard.entry(page), entry.draw == .scene {
            LayoutBoard(page: page, project: project, entry: entry, data: data, about: content().title, book: book).id(PlayerLayoutLibrary.shared.revision)
                .onAppear { data.connect(store, push: { openRoute?($0) }, search: {}); data.held = LayoutBoard.isHandingOver; link() }
                .onChange(of: content(), initial: true) { _, now in link(); data.show(now.title, items: now.items, related: now.related, wide: now.wide, away: now.away, open: open) }
        } else { standard() }
    }
    private func link() { data.does = does; data.more = more; data.read = does["read"] ?? {} }
}

/// The blocks of a page about one thing (a title, a video, an album, a book…) in the order and look the project's script
/// gives them, else `standard`.
struct LayoutDetail<Standard: View>: View {
    /// The page's own blocks by name, and the size a script asks for; nil for one there is nothing for.
    typealias Part = (String, CGFloat?) -> AnyView?
    private struct Content: Equatable { let title: PageData.Title, items: [PageData.Row], wide: Bool, playing: Bool }
    private let page: LayoutProject.Page
    private let content: (Bool) -> Content
    private let open: (Int) -> Void
    private let read: () -> Void
    private let part: Part
    private let standard: () -> Standard
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var data: PageData
    @State private var runner = LayoutRunner()
    @State private var stage = LayoutStage()
    private var library: PlayerLayoutLibrary { .shared }

    /// `items`: its songs or chapters, which `open` plays or reads from.
    init(page: LayoutProject.Page, title: @autoclosure @escaping () -> PageData.Title, items: @autoclosure @escaping () -> [PageData.Row] = [], wide: Bool = false,
         open: @escaping (Int) -> Void = { _ in }, read: @escaping () -> Void = {}, part: @escaping Part, @ViewBuilder standard: @escaping () -> Standard) {
        self.page = page; self.open = open; self.read = read; self.part = part; self.standard = standard
        content = { Content(title: title(), items: items(), wide: wide, playing: $0) }
        _data = State(initialValue: PageData(page))
    }

    var body: some View {
        if let project = library.redraws(page) {
            LayoutBlocks(page: page, project: project, data: data, runner: runner, stage: stage.file(project, page) == nil ? nil : stage, part: part)
                .modifier(LayoutScene(project: project, page: page, data: data, stage: stage))
                .id(library.revision)
                .onAppear { data.connect(store, push: { openRoute?($0) }, search: {}); data.read = read }
                .onChange(of: content((page == .album || page == .artist) && store.music.isPlaying), initial: true) { _, now in data.show(now.title, items: now.items, wide: now.wide, playing: now.playing, open: open) }
        } else { standard() }
    }
}

/// The sections of the app's own page where a project's script puts them (`"base": "standard"`), else as they are: `standard`.
/// The page around them stays the app's, so a script that changes nothing leaves the page as it was.
struct LayoutSections<Standard: View>: View {
    private struct Shown: Equatable { let sections: [String], eager: Int?, wide: Bool, panel: String?, title: PageData.Title? }
    let page: LayoutProject.Page
    private let shown: Shown
    private let fills: Bool
    private let part: (String, CGFloat?) -> AnyView?
    private let standard: () -> Standard
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var data: PageData
    @State private var runner = LayoutRunner(remembers: true)
    private var library: PlayerLayoutLibrary { .shared }

    /// `sections`: those there are now, in the page's order. `eager`: how many of them are laid out at once.
    init(page: LayoutProject.Page, sections: [String] = [], eager: Int? = nil, wide: Bool = false, panel: String? = nil, fills: Bool = false, title: PageData.Title? = nil,
         part: @escaping (String, CGFloat?) -> AnyView?, @ViewBuilder standard: @escaping () -> Standard) {
        self.page = page; self.fills = fills; self.part = part; self.standard = standard
        shown = Shown(sections: sections, eager: eager, wide: wide, panel: panel, title: title)
        _data = State(initialValue: PageData(page))
    }
    static func arranges(_ page: LayoutProject.Page) -> Bool { PlayerLayoutLibrary.shared.drawing(page)?.pages[page]?.standard == true }

    var body: some View {
        if let project = library.drawing(page), project.pages[page]?.standard == true {
            LayoutBlocks(page: page, project: project, data: data, runner: runner, fills: fills, eager: true, part: part)
                .modifier(LayoutPageFeed(page: page, data: data))
                .id(library.revision)
                .onAppear { data.connect(store, push: { openRoute?($0) }, search: {}); if page == .watchNow { data.watchNow() } }
                .onChange(of: store.continueWatching.map(\.updatedAt)) { if page == .watchNow { data.watchNow() } }
                .onChange(of: store.homeFavoriteCards.count) { if page == .watchNow { data.watchNow() } }
                .onChange(of: shown, initial: true) { _, now in
                    data.arrange(now.sections, eager: now.eager, wide: now.wide, panel: now.panel)
                    if let title = now.title { data.show(title, wide: now.wide) }
                }
        } else { standard() }
    }
}

/// The music player as the project's script lays it out over the whole screen. The script says what stands
/// where; the time, the lyrics and the covers move by themselves in the player's own parts.
struct LayoutMusicPlayer<Ground: View>: View {
    let project: LayoutProject
    let now: PageData.Playing
    let part: (String, CGFloat?) -> AnyView?
    let show: (String?) -> Void
    /// Room for the way out, over the script's views but not its background.
    let top: CGFloat
    /// Behind it, unless the script has a background of its own.
    @ViewBuilder let ground: () -> Ground
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var data = PageData(.musicPlayer)
    @State private var runner = LayoutRunner()
    @State private var stage = LayoutStage()

    var body: some View {
        let scene = stage.file(project, .musicPlayer)
        // In a stack of its own: on the script's views themselves the ground would be made anew whenever they become others
        // (lyrics, the queue, an iPhone turned on its side), and the scene would go black and start over.
        ZStack {
            LayoutBlocks(page: .musicPlayer, project: project, data: data, runner: runner, fills: true, ownsPage: true, stage: scene == nil ? nil : stage, part: part).id(PlayerLayoutLibrary.shared.revision)
        }
            .padding(.top, top).padding(.bottom, 6)
            // As the preview and the website show it: without a scene the page keeps off the sides, and its background doesn't.
            .padding(.horizontal, scene == nil ? LayoutPreview.playerMargin : 0)
            .background {
                ZStack {
                    if let scene {
                        Color.black
                        LayoutSceneGround(project: project, page: .musicPlayer, file: scene, data: data, stage: stage)
                        SongClock(music: store.music, stage: stage)
                    } else { ground(); LayoutBlocks.background(runner, data, project) }
                }.ignoresSafeArea()
            }
            .onAppear { data.connect(store, push: { openRoute?($0) }, search: {}); data.showPanel = show }
            .onChange(of: now, initial: true) { _, now in data.play(now) }
    }

    /// Tells the scene where the song is, every few seconds and after a jump, without drawing the player again.
    private struct SongClock: View {
        let music: MusicPlaybackSession, stage: LayoutStage
        var body: some View { Color.clear.onChange(of: [(music.position / 2).rounded(.down) * 2, music.duration ?? 0], initial: true) { _, now in stage.tell(now) } }
    }
}

/// The 3D scene behind a page of views that scrolls, and its darkness.
private struct LayoutScene: ViewModifier {
    let project: LayoutProject, page: LayoutProject.Page, data: PageData, stage: LayoutStage
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let scene = stage.file(project, page), dark = project.pages[page]?.isDark(scene: scene != nil) == true
        content
            .background(alignment: .top) {
                if let scene {
                    ZStack {
                        // Before the scene is there.
                        if dark { Color.black.padding(-1500) }
                        LayoutSceneGround(project: project, page: page, file: scene, data: data, stage: stage)
                    }
                } else if dark, page.isAboutOne { Color.black.padding(-1500) }
            }
            .environment(\.colorScheme, dark ? .dark : scheme)
            .barsColorScheme(dark ? .dark : nil)
            .modifier(DarkBar(on: dark))
    }
    /// What scrolls under the bar of a dark page stays dark there in the light appearance too.
    private struct DarkBar: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View { if on { content.toolbarBackground(Color.black.opacity(0.72), for: .navigationBar) } else { content } }
    }
}

/// Runs a page's script and draws the views it answers with. It runs when the data changes, an answer comes or something
/// is touched, never for a frame.
struct LayoutBlocks: View {
    let page: LayoutProject.Page
    let project: LayoutProject
    let data: PageData
    let runner: LayoutRunner
    /// Takes the whole screen and doesn't scroll.
    var fills = false
    /// All of its views are laid out at once, as the app's own page does; not only those near the screen.
    var eager = false
    /// The outermost view's background is behind the whole page, which draws it (`background`).
    var ownsPage = false
    /// The 3D scene behind it, while there is one.
    var stage: LayoutStage?
    var part: (String, CGFloat?) -> AnyView? = { _, _ in nil }
    @Environment(\.colorScheme) private var scheme

    static func background(_ runner: LayoutRunner, _ data: PageData, _ project: LayoutProject) -> some View {
        let views = runner.answer?.view.modifiers.filter { $0.name == "background" }.compactMap(\.view) ?? []
        // The last one given lies furthest back.
        return ForEach(views.reversed(), id: \.id) { LayoutNodeView(node: $0, level: $0.modifiers.count, draw: .init(part: { _, _ in nil }, call: { runner.call($0, $1, seen: $2) }, named: data.named, project: project)) }
    }

    var body: some View {
        Group {
            if let view = runner.answer?.view {
                LayoutNodeView(node: view, level: view.modifiers.count, root: !fills && !eager, ownsPage: ownsPage || page.isAboutOne || page.isAboutTitle, draw: .init(part: part, call: { runner.call($0, $1, seen: $2) }, named: data.named, project: project, stage: stage))
            } else { Color.clear.frame(height: 1) }
        }
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil)
        // On a page whose ground is the app's: over all of it, or from its picture's top down.
        .background { if !ownsPage, page.isAboutOne || page.isAboutTitle { Self.background(runner, data, project).padding(page.isAboutTitle ? [.horizontal, .bottom] : .all, -1500) } }
        .onAppear { runner.dark = scheme == .dark; runner.scene = stage != nil; runner.start(project, page, data) }
        .onChange(of: stage != nil) { _, there in runner.scene = there; runner.update() }
        .onChange(of: scheme) { runner.dark = scheme == .dark; runner.update() }
        .onChange(of: data.value) { runner.update() }
        .onChange(of: data.notes) { runner.update() }
        .onDisappear { runner.pause() }
    }
}

@MainActor @Observable final class LayoutRunner {
    private(set) var answer: PlayerLayoutScript.Answer?
    @ObservationIgnored private var script: PlayerLayoutScript?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var waiting: [(PlayerLayoutScript) async throws -> PlayerLayoutScript.Answer] = []
    @ObservationIgnored private var asking: [String: Task<Void, Never>] = [:]
    /// Questions without an answer yet, and those about this device, whose answer changes. The page asks them anew when it is back.
    @ObservationIgnored private var open: [String: PlayerLayoutScript.Ask] = [:]
    @ObservationIgnored private var told: [String: JSONValue] = [:]
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var data: PageData?
    @ObservationIgnored private var page = LayoutProject.Page.explore
    @ObservationIgnored private var stale = true
    @ObservationIgnored var dark = false
    @ObservationIgnored var scene = false
    /// A page that opens again shows what its script answered last until it has answered anew, so the app's own page doesn't blink.
    @ObservationIgnored private let remembers: Bool
    private static var kept: [LayoutProject.Page: (revision: Int, answer: PlayerLayoutScript.Answer)] = [:]
    /// A picture of a layout being made: what goes wrong there is no fault of the page in use.
    @ObservationIgnored private let failed: ((String) -> Void)?
    @ObservationIgnored private let answered: () -> Void
    init(remembers: Bool = false, failed: ((String) -> Void)? = nil, answered: @escaping () -> Void = {}) { self.remembers = remembers; self.failed = failed; self.answered = answered }

    func start(_ project: LayoutProject, _ page: LayoutProject.Page, _ data: PageData) {
        self.data = data; self.page = page
        if remembers, answer == nil, let last = Self.kept[page], last.revision == PlayerLayoutLibrary.shared.revision { answer = last.answer }
        if paused { paused = false; for ask in open.values { find(ask, data) } }
        guard script == nil, work == nil else { return advance() }
        work = Task { [weak self] in
            do {
                let script = try await PlayerLayoutScript.load(project, page: page)
                self?.script = script; self?.work = nil; self?.advance()
            } catch { self?.fail(error) }
        }
    }
    func pause() { paused = true; asking.values.forEach { $0.cancel() }; asking = [:] }
    func update() { stale = true; advance() }
    /// `seen`: it came on screen, which nobody did: it can't open, play or change anything.
    func call(_ handler: Int, _ input: JSONValue? = nil, seen: Bool = false) {
        let run = answer?.run ?? 0
        guard waiting.count < (seen ? 60 : 10) else { return }
        waiting.append {
            guard let input else { let answer = try await $0.call(handler, of: run); return seen ? answer.quiet : answer }
            return try await $0.call(handler, input: input, of: run)
        }
        advance()
    }

    /// One run at a time.
    private func advance() {
        guard work == nil, let script, let data, stale || !waiting.isEmpty else { return }
        var known = data.value.object ?? [:]
        known["dark"] = .bool(dark); known["scene"] = .bool(scene); known["saved"] = .object(data.notes)
        let value = JSONValue.object(known), next: (PlayerLayoutScript) async throws -> PlayerLayoutScript.Answer
        if stale { stale = false; next = { try await $0.render(page: value) } } else { next = waiting.removeFirst() }
        work = Task { [weak self] in
            do {
                let answer = try await next(script)
                guard let self else { return }
                self.work = nil
                // The first answer is the page opening, which nothing has to come in over.
                if self.answer != nil, answer.view != self.answer?.view { withAnimation(.smooth(duration: 0.25)) { self.answer = answer } } else { self.answer = answer }
                self.answered()
                if self.remembers { Self.kept[self.page] = (PlayerLayoutLibrary.shared.revision, answer) }
                for command in answer.commands { data.run(command) }
                for ask in answer.asks { self.find(ask, data) }
                self.advance()
            } catch { self?.fail(error) }
        }
    }
    private func find(_ ask: PlayerLayoutScript.Ask, _ data: PageData) {
        // A page that asks something new for every word typed: the oldest it no longer shows are let go of.
        if open.count >= 150, let old = open.keys.first(where: { $0 != ask.key }) { open[old] = nil; told[old] = nil }
        open[ask.key] = ask
        guard !paused else { return }
        asking[ask.key]?.cancel()
        asking[ask.key] = Task { [weak self] in
            // No network is no mistake of the script: it goes on without that answer. The question is still
            // answered, with nothing, so the script asks it again later (prelude.js) instead of waiting on an
            // answer that will never come, and the asking task is let go below.
            var value: JSONValue?, mistake: String?, follows = false
            do {
                if let here = try data.follow(ask.name, ask.options, changed: { [weak self] in
                    // A burst of changes is one.
                    Task { try? await Task.sleep(for: .milliseconds(250)); if let self, !self.paused, self.open[ask.key] != nil { self.find(ask, data) } }
                }) { value = here; follows = true } else { value = try await data.answer(ask.name, ask.options) }
            } catch let error as PageData.Refusal { mistake = error.localizedDescription } catch { }
            guard let self, !Task.isCancelled else { return }
            self.asking[ask.key] = nil
            if follows { if self.told[ask.key] == value { return }; self.told[ask.key] = value } else { self.open[ask.key] = nil }
            self.waiting.append { try await $0.answered(ask, value: value, error: mistake) }
            self.advance()
        }
    }
    private func fail(_ error: Error) { if let failed { failed(error.localizedDescription) } else { PlayerLayoutLibrary.shared.failed(page, error.localizedDescription) } }
}

/// A view of a script's answer, with the first `level` of its modifiers around it.
private struct LayoutNodeView: View {
    struct Draw {
        let part: (String, CGFloat?) -> AnyView?, call: (Int, JSONValue?, Bool) -> Void, named: PageData.Covers, project: LayoutProject
        var stage: LayoutStage?
    }
    let node: PlayerLayoutNode
    let level: Int
    var root = false, ownsPage = false
    let draw: Draw

    var body: some View { AnyView(content) }
    private var inner: LayoutNodeView { LayoutNodeView(node: node, level: level - 1, root: root, ownsPage: ownsPage, draw: draw) }
    private func child(_ node: PlayerLayoutNode) -> LayoutNodeView { LayoutNodeView(node: node, level: node.modifiers.count, draw: draw) }

    @ViewBuilder private var content: some View {
        if level > 0 {
            let modifier = node.modifiers[level - 1], value = modifier.value.object ?? [:]
            switch modifier.name {
            case "padding": inner.padding(EdgeInsets(top: length(value["top"]) ?? 0, leading: length(value["left"]) ?? 0, bottom: length(value["bottom"]) ?? 0, trailing: length(value["right"]) ?? 0))
            case "frame": framed(value)
            case "scale": inner.scaleEffect(CGFloat(min(10, max(0.1, modifier.value.number ?? 1))))
            case "offset": inner.offset(x: length(value["x"], least: -5000) ?? 0, y: length(value["y"], least: -5000) ?? 0)
            case "opacity": inner.opacity(modifier.value.number ?? 1)
            case "glass":
                let radius = length(value["radius"]) ?? 1000
                inner.glassSurface(Self.color(value["tint"]?.string).map { .regular.tint($0) } ?? .regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            case "background":
                if let view = modifier.view, !ownsPage { inner.background { child(view) } } else { inner }
            case "overlay": if let view = modifier.view { inner.overlay { child(view) } } else { inner }
            case "tap": inner.contentShape(Rectangle()).onTapGesture { tapped(modifier.value) }.accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            case "shadow": inner.shadow(color: Self.color(value["color"]?.string) ?? .black.opacity(0.3), radius: min(80, length(value["radius"]) ?? 0), y: min(40, (length(value["radius"]) ?? 0) / 2))
            case "rotation": inner.rotationEffect(.degrees(modifier.value.number ?? 0))
            case "blur": inner.blur(radius: min(80, length(modifier.value) ?? 0))
            case "clip": inner.clipShape(RoundedRectangle(cornerRadius: length(modifier.value) ?? 0, style: .continuous))
            case "ratio": inner.aspectRatio(min(20, max(0.05, modifier.value.number ?? 1)), contentMode: .fit)
            case "appear": inner.onAppear { if let handler = modifier.value.int { draw.call(handler, nil, true) } }
            case "press": inner.contentShape(Rectangle()).onLongPressGesture { tapped(modifier.value) }
            default: inner
            }
        } else { bare }
    }
    private func tapped(_ value: JSONValue) { if let handler = value.int { draw.call(handler, nil, false) } }

    @ViewBuilder private func framed(_ value: [String: JSONValue]) -> some View {
        let align = Self.alignment(value["align"]?.string)
        let least = (width: length(value["minWidth"]), height: length(value["minHeight"])), most = (width: length(value["maxWidth"]), height: length(value["maxHeight"]))
        let fills = (width: Self.fills(value["width"]), height: Self.fills(value["height"]))
        let sized = inner.frame(width: length(value["width"]), height: length(value["height"]), alignment: align)
            .frame(minWidth: least.width, maxWidth: fills.width || Self.fills(value["maxWidth"]) ? .infinity : most.width,
                   minHeight: least.height, maxHeight: fills.height || Self.fills(value["maxHeight"]) ? .infinity : most.height, alignment: align)
        if let part = value["width"]?.object?["percent"]?.number {
            // Of the page, or of the row it scrolls in.
            sized.containerRelativeFrame(.horizontal, alignment: align) { room, _ in room * min(1, max(0, part)) }
        } else { sized }
    }

    @ViewBuilder private var bare: some View {
        let options = node.options, gap = length(options["spacing"]) ?? 8, align = Self.alignment(options["align"]?.string)
        switch node.kind {
        case .v: if root || options["lazy"] == .bool(true) { LazyVStack(alignment: align.horizontal, spacing: gap) { children } } else { VStack(alignment: align.horizontal, spacing: gap) { children } }
        case .h: HStack(alignment: align.vertical, spacing: gap) { children }
        case .z: ZStack(alignment: align) { children }
        case .fits: ViewThatFits(in: .horizontal) { children }
        case .rail:
            ScrollView(.horizontal) { LazyHStack(alignment: align.vertical, spacing: gap) { children }.padding(.horizontal, length(options["inset"]) ?? 20) }
                .scrollIndicators(.hidden).scrollClipDisabled()
        case .grid:
            let item = options["min"] != nil ? [GridItem(.adaptive(minimum: max(40, length(options["min"]) ?? 110)), spacing: gap, alignment: align)]
                : Array(repeating: GridItem(.flexible(), spacing: gap, alignment: align), count: min(12, max(1, options["columns"]?.int ?? 3)))
            LazyVGrid(columns: item, alignment: align.horizontal, spacing: length(options["rows"]) ?? gap) { children }
        case .pages:
            let inset = length(options["inset"]) ?? 20
            ScrollView(.horizontal) { LazyHStack(alignment: align.vertical, spacing: gap) { ForEach(node.children, id: \.id) { child($0).containerRelativeFrame(.horizontal) } }.scrollTargetLayout() }
                .contentMargins(.horizontal, inset, for: .scrollContent).scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
        case .progress:
            let color = Self.color(options["color"]?.string) ?? .accentColor, track = Self.color(options["track"]?.string) ?? .primary.opacity(0.15), width = min(60, max(1, length(options["width"]) ?? 4)), part = options["value"]?.number ?? 0
            Group {
                if options["ring"] == .bool(true) {
                    Circle().inset(by: width / 2).stroke(track, lineWidth: width).overlay { Circle().inset(by: width / 2).trim(from: 0, to: part).stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round)).rotationEffect(.degrees(-90)) }.aspectRatio(1, contentMode: .fit)
                } else {
                    Capsule().fill(track).overlay(alignment: .leading) { GeometryReader { room in Capsule().fill(color).frame(width: part > 0 ? max(width, room.size.width * part) : 0) } }.frame(height: width)
                }
            }.accessibilityElement().accessibilityValue(Text(part, format: .percent.precision(.fractionLength(0))))
        case .field: LayoutField(text: options["text"]?.string ?? "", prompt: options["prompt"]?.string ?? "") { say(options, .string($0)) }
        case .toggle: Toggle(options["label"]?.string ?? "", isOn: Binding(get: { options["on"] == .bool(true) }, set: { say(options, .bool($0)) })).tint(.accentColor)
        case .slider:
            let from = options["from"]?.number ?? 0, to = max(from + 0.000_001, options["to"]?.number ?? 1)
            LayoutSlider(value: min(to, max(from, options["value"]?.number ?? from)), range: from...to, label: options["label"]?.string ?? "") { say(options, .number($0)) }
        case .choices:
            Menu {
                ForEach(Array((options["items"]?.array ?? []).prefix(60).enumerated()), id: \.offset) { _, one in
                    let one = one.object ?? [:], icon = one["on"] == .bool(true) ? "checkmark" : one["icon"]?.string ?? ""
                    Button { tapped(one["action"] ?? .null) } label: { if icon.isEmpty { Text(one["name"]?.string ?? "") } else { Label(one["name"]?.string ?? "", systemImage: icon) } }
                }
            } label: { children.contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(options["label"]?.string ?? "")
        case .spacer: Spacer(minLength: 0)
        case .text:
            let font = options["font"]?.object
            Text(options["text"]?.string ?? "").contentTransition(.identity).font(Font(Self.font(min(200, max(6, length(font?["size"]) ?? 15)), UIFont.Weight(layout: font?["weight"]?.string), font?["design"]?.string)))
                .foregroundStyle(Self.color(options["color"]?.string) ?? .primary).lineLimit(options["lines"]?.int).multilineTextAlignment(options["align"]?.string == "center" ? .center : .leading)
        case .icon:
            Image(systemName: options["name"]?.string ?? "questionmark").font(.system(size: min(200, max(6, length(options["size"]) ?? 17)), weight: .semibold))
                .foregroundStyle(Self.color(options["color"]?.string) ?? .primary)
        case .shape: shape(options)
        case .cover: cover(options)
        case .button:
            Button { tapped(options["action"] ?? .null) } label: { children }.buttonStyle(.plain).accessibilityLabel(options["label"]?.string ?? "")
        case .part where node.part == "SceneSpace": if let stage = draw.stage { LayoutSceneSpace(stage: stage) } else { Color.clear }
        case .part: if let name = node.part, let view = draw.part(name, length(options["size"]).map { min(2000, max(10, $0)) }) { view }
        case .shade: EmptyView()
        }
    }
    private var children: some View { ForEach(node.children, id: \.id) { child($0) } }
    private func say(_ options: [String: JSONValue], _ input: JSONValue) { if let handler = options["action"]?.int { draw.call(handler, input, false) } }

    private func shape(_ options: [String: JSONValue]) -> some View {
        let radius = options["circle"] != nil || options["capsule"] != nil ? 1000 : length(options["radius"]) ?? 0
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous), stroke = options["stroke"]?.object
        let colors = options["fill"]?.object?["gradient"]?.array?.compactMap { Self.color($0.string) } ?? [Self.color(options["fill"]?.string) ?? (stroke == nil ? .primary : .clear)]
        let fill = options["fill"]?.object, to = Self.point(fill?["to"]?.string)
        let paint = fill?["radial"] == .bool(true) ? AnyShapeStyle(EllipticalGradient(colors: colors)) : AnyShapeStyle(LinearGradient(colors: colors, startPoint: UnitPoint(x: 1 - to.x, y: 1 - to.y), endPoint: to))
        let drawn = outline.fill(paint)
            .overlay { if let stroke { outline.strokeBorder(Self.color(stroke["color"]?.string) ?? .primary, lineWidth: length(stroke["width"]) ?? 1) } }
        // A ratio of nil would be the shape's ideal size, a square.
        return Group { if options["circle"] == nil { drawn } else { drawn.aspectRatio(1, contentMode: .fit) } }
    }
    private static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ design: String?) -> UIFont {
        let plain = UIFont.systemFont(ofSize: size, weight: weight)
        let kind: UIFontDescriptor.SystemDesign? = switch design { case "serif": .serif; case "rounded": .rounded; case "monospaced": .monospaced; default: nil }
        return kind.flatMap { plain.fontDescriptor.withDesign($0) }.map { UIFont(descriptor: $0, size: size) } ?? plain
    }
    private func cover(_ options: [String: JSONValue]) -> some View {
        let blur = min(80, length(options["blur"]) ?? 0), address = options["address"]?.string ?? "", found = URL(string: address).flatMap(draw.named.find)
        return Color.clear.aspectRatio(min(10, max(0.1, length(options["ratio"]) ?? 1)), contentMode: .fit)
            .overlay {
                if let data = draw.project.assets[address] { LayoutPicture(data: data) } else { PosterImage(url: found?.url, headers: found?.headers ?? [:], symbol: options["person"] == nil ? "film" : "person.fill").blur(radius: blur, opaque: blur > 0) }
            }
            .clipShape(RoundedRectangle(cornerRadius: length(options["radius"]) ?? 0, style: .continuous))
    }

    private static func fills(_ value: JSONValue?) -> Bool { value?.object?["fill"] != nil }
    private func length(_ value: JSONValue?, least: CGFloat = 0) -> CGFloat? { value?.number.map { min(5000, max(least, CGFloat($0))) } }
    private static func color(_ name: String?) -> Color? {
        switch name { case nil: nil; case "primary": .primary; case "secondary": .secondary; case "accent": .accentColor; default: UIColor(layout: name).map(Color.init(uiColor:)) }
    }
    /// Where a gradient goes to: the bottom, unless it says so.
    private static func point(_ name: String?) -> UnitPoint {
        switch name { case "top": .top; case "leading": .leading; case "trailing": .trailing; case "topLeading": .topLeading; case "topTrailing": .topTrailing; case "bottomLeading": .bottomLeading; case "bottomTrailing": .bottomTrailing; default: .bottom }
    }
    /// "topLeading", "bottom", "center"…
    private static func alignment(_ name: String?) -> Alignment {
        let name = name?.lowercased() ?? ""
        return Alignment(horizontal: name.hasSuffix("leading") ? .leading : name.hasSuffix("trailing") ? .trailing : .center, vertical: name.hasPrefix("top") ? .top : name.hasPrefix("bottom") ? .bottom : .center)
    }
}

/// What is typed is the field's own until the script says another text, so a slow script never takes a letter back.
private struct LayoutField: View {
    let text: String, prompt: String, said: (String) -> Void
    @State private var typed = ""
    @State private var told: String?
    var body: some View {
        TextField(prompt, text: $typed).textFieldStyle(.plain).submitLabel(.search).autocorrectionDisabled()
            .onSubmit { tell() }
            .onChange(of: text, initial: true) { _, now in if now != told { typed = now; told = now } }
            .task(id: typed) { do { try await Task.sleep(for: .milliseconds(400)) } catch { return }; tell() }
    }
    private func tell() { let now = String(typed.prefix(500)); guard now != (told ?? text) else { return }; told = now; said(now) }
}
/// Tells the script where it was let go.
private struct LayoutSlider: View {
    let value: Double, range: ClosedRange<Double>, label: String, said: (Double) -> Void
    @State private var now = 0.0
    var body: some View {
        Slider(value: $now, in: range) { Text(label) } onEditingChanged: { if !$0 { said(now) } }
            .onChange(of: value, initial: true) { now = value }
    }
}

/// A picture of the project, decoded once.
private struct LayoutPicture: View {
    let data: Data
    @State private var picture: UIImage?
    var body: some View {
        Color.clear.overlay { if let picture { Image(uiImage: picture).resizable().scaledToFill() } }
            .task { picture = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 1600, height: 1600)) ?? UIImage(data: data) }
    }
}
#endif
