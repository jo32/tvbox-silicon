#if os(iOS)
import SwiftUI
import TVCore

/// What the pictures of a layout are full of: open films that anybody may show (Blender Studio, CC BY), and books, comics and
/// albums that don't exist. So a published layout never says what its maker watches, reads or listens to.
@MainActor @Observable final class LayoutSamples {
    static let shared = LayoutSamples()
    private(set) var ready = false
    /// The films are there, not drawn.
    @ObservationIgnored private(set) var real = false
    @ObservationIgnored private(set) var titles: [TMDBCatalog.Item] = []
    @ObservationIgnored private(set) var books: [Work] = []
    @ObservationIgnored private(set) var songs: [Work] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    struct Work { let name: String, author: String, cover: URL? }

    private static let films = [45745, 1177628, 133701, 891761, 358332, 10378, 717986, 406956, 498482, 9761, 253774]
    /// Known without a network, for a device that has none.
    private static let names = ["Sintel", "Wing It!", "Tears of Steel", "Sprite Fright", "Cosmos Laundromat", "Big Buck Bunny", "Coffee Run", "Caminandes"]
    private static var chinese: Bool { L10n.resolvedLanguage().hasPrefix("zh") }
    private static var shelf: [(String, String)] {
        chinese ? [("山海来信", "林见川"), ("长夜灯塔", "沈舟"), ("雨巷旧书店", "许南枝"), ("第七座钟楼", "顾行之"), ("云上邮差", "叶疏桐"), ("沙丘尽头", "陆望"), ("夏日航线", "苏眠"), ("月亮修理铺", "程星野"), ("北方有鲸", "江晚")]
            : [("Letters from the Coast", "M. Hale"), ("The Last Lighthouse", "Ada Moor"), ("A Shop for Old Books", "J. Winter"), ("The Seventh Bell", "R. Lowell"), ("Postman of the Clouds", "Iris Vale"), ("Where the Dunes End", "T. Marsh"), ("Summer Route", "Nell Frost"), ("The Moon Repair Shop", "O. Finch"), ("North of Whales", "E. Reed")]
    }
    private static var tracks: [(String, String)] {
        chinese ? [("傍晚的海", "白噪岛"), ("纸灯笼", "南风乐队"), ("慢车", "白噪岛"), ("候鸟电台", "周行"), ("玻璃花园", "南风乐队"), ("凌晨四点", "周行"), ("无人公路", "白噪岛"), ("潮汐", "林深")]
            : [("Evening Tide", "Quiet Harbor"), ("Paper Lanterns", "The South Winds"), ("Slow Train", "Quiet Harbor"), ("Migrant Radio", "Jonah Lake"), ("Glass Garden", "The South Winds"), ("Four in the Morning", "Jonah Lake"), ("Empty Highway", "Quiet Harbor"), ("Tides", "Lin Deep")]
    }
    static var overview: String { L10n.text("What this title is about stands here, in a few lines, as on every title's page.") }

    /// Fetches the films' pictures, once; what can't be had is drawn.
    func prepare() async {
        if work == nil {
            work = Task {
                books = Self.shelf.map { Work(name: $0.0, author: $0.1, cover: Self.drawn($0.0, $0.1, CGSize(width: 240, height: 360))) }
                songs = Self.tracks.map { Work(name: $0.0, author: $0.1, cover: Self.drawn($0.0, nil, CGSize(width: 300, height: 300))) }
                let found = await DiscoverTitles.items(Self.films.map { (type: .movie, id: $0) }).compactMap { $0 }
                titles = found.count > 5 ? found : Self.names.enumerated().map { index, name in
                    TMDBCatalog.Item(id: -1 - index, mediaType: .movie, name: name, originalName: name, year: 2020, overview: Self.overview, poster: Self.drawn(name, nil, CGSize(width: 240, height: 360)),
                                     backdrop: Self.drawn(name, nil, CGSize(width: 480, height: 270)), rating: 7.6, genreIDs: [16, 12], date: nil)
                }
                await withTaskGroup(of: Void.self) { group in
                    for url in titles.flatMap({ [$0.poster, $0.backdrop] }).compactMap({ $0 }) { group.addTask { await PosterImage.fetch(url) } }
                }
                ready = true; real = found.count > 5
                // Without a network they were drawn: the films are asked for again next time.
                if found.count <= 5 { work = nil }
            }
        }
        await work?.value
    }
    /// A picture as its own address. The scene alone when there is no author to print.
    private static func drawn(_ title: String, _ author: String?, _ size: CGSize) -> URL? {
        let renderer = ImageRenderer(content: DrawnCover(title: title, author: author ?? "", wordless: author == nil).frame(width: size.width, height: size.height))
        renderer.scale = 2; renderer.isOpaque = true
        return renderer.uiImage?.jpegData(compressionQuality: 0.8).flatMap { URL(string: "data:image/jpeg;base64," + $0.base64EncodedString()) }
    }
    func rows(_ count: Int = 8) -> [PageData.Row] {
        songs.prefix(count).enumerated().map { .init(name: $1.name, artist: $1.author, album: songs[0].name, duration: Double(180 + $0 * 17), poster: $1.cover, current: $0 == 0) }
    }
    static func chapters(_ count: Int = 24) -> [PageData.Row] { (1...count).map { .init(name: L10n.text("Chapter %lld", $0), read: $0 < 4, current: $0 == 4) } }
    var volumes: [PageData.Volume] {
        books.enumerated().map { .init(id: "sample/\($0)", name: $1.name, author: $1.author, poster: $1.cover, read: 4 + $0 * 9, total: 90, progress: Double(4 + $0 * 9) / 90, fresh: $0 % 3 == 1 ? 2 : 0, started: $0 < 6, place: L10n.text("Chapter %lld", 4 + $0 * 9)) }
    }
}

/// A page of a layout as it looks on an iPhone, with samples in it: what a layout's pictures are taken of. Nothing in it
/// can be used, unless `live` takes what is tapped: the page it leads to.
struct LayoutPreview: View {
    let project: LayoutProject
    let page: LayoutProject.Page
    var live: (@MainActor (LayoutProject.Page) -> Void)?
    var back: (@MainActor () -> Void)?
    var failed: @MainActor @Sendable (String) -> Void = { _ in }
    var ready: @MainActor @Sendable () -> Void = {}
    @State private var data: PageData
    @State private var runner: LayoutRunner
    @State private var stage = LayoutStage()
    @State private var night: Bool?
    @Environment(\.colorScheme) private var scheme
    static let size = CGSize(width: 402, height: 874), sideways = CGSize(width: 874, height: 402)
    static func size(_ page: LayoutProject.Page) -> CGSize { page == .player ? sideways : size }
    private static let safe = EdgeInsets(top: 112, leading: 0, bottom: 34, trailing: 0)
    private var samples: LayoutSamples { .shared }
    private var film: TMDBCatalog.Item? { samples.titles.first }

    init(project: LayoutProject, page: LayoutProject.Page, live: (@MainActor (LayoutProject.Page) -> Void)? = nil, back: (@MainActor () -> Void)? = nil, failed: @escaping @MainActor @Sendable (String) -> Void = { _ in }, ready: @escaping @MainActor @Sendable () -> Void = {}) {
        self.project = project; self.page = page; self.failed = failed; self.ready = ready; self.live = live; self.back = back
        let data = PageData(page); data.dress(.shared)
        if let live { Self.answer(data, live) }
        _data = State(initialValue: data)
        _runner = State(initialValue: LayoutRunner(failed: failed, answered: ready))
    }
    private var entry: LayoutProject.Entry? { project.pages[page] }
    private var dark: Bool { page == .musicPlayer || page == .player || entry?.isDark(scene: stage.file(project, page) != nil) == true || (night ?? (scheme == .dark)) }

    var body: some View {
        ZStack(alignment: .top) {
            if page == .player { player } else {
                ground
                content
                chrome
            }
        }
        .frame(width: Self.size(page).width, height: Self.size(page).height)
        .clipped()
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.horizontalSizeClass, .compact)
        // The player's own buttons reach AirPlay and the like, so it is only looked at.
        .allowsHitTesting(live != nil && page != .player).accessibilityHidden(live == nil)
    }
    /// What a script's buttons do here: they open the layout's own pages and work the made-up music, and reach nothing of the viewer's.
    private static func answer(_ data: PageData, _ live: @escaping @MainActor (LayoutProject.Page) -> Void) {
        let page = data.page, songs = LayoutSamples.shared.rows()
        var now = PageData.Playing(song: songs.first ?? .init(), upNext: Array(songs.dropFirst()), first: 1, playing: true)
        data.playerRun = { [weak data] command in
            switch command.name {
            case "open", "play":
                let id = command.text ?? "", kind = id.split(separator: "/").prefix(2).joined(separator: "/")
                if id.hasPrefix("title/") { live(.detail) }
                else if id.hasPrefix("volume/") || id.hasPrefix("resume/") { live(page == .books || page == .book ? .book : .comic) }
                else if kind == "list/albums" || kind == "list/charts" || id.hasPrefix("place/") || id.hasPrefix("all/") { live(.album) }
                else if id.hasPrefix("list/") || id.hasPrefix("now/") || id == "player" || id.hasPrefix("row/") && (page == .album || page == .artist) { live(.musicPlayer) }
            case "close" where page == .musicPlayer: live(.music)
            case "playPause" where page == .musicPlayer: now.playing.toggle(); data?.play(now)
            case "next" where page == .musicPlayer && !now.upNext.isEmpty: now.upNext.append(now.song); now.song = now.upNext.removeFirst(); data?.play(now)
            case "previous" where page == .musicPlayer && !now.upNext.isEmpty: now.upNext.insert(now.song, at: 0); now.song = now.upNext.removeLast(); data?.play(now)
            case "repeat" where page == .musicPlayer: now.repeats.toggle(); data?.play(now)
            case "show" where page == .musicPlayer: now.panel = command.text.flatMap { $0.isEmpty ? nil : $0 }; data?.play(now); data?.arrange(LayoutSampleParts.sections(page), eager: nil, wide: false, panel: now.panel)
            default: break
            }
        }
    }

    @ViewBuilder private var ground: some View {
        switch page {
        case .detail:
            Backdrop()
            PosterImage(url: film?.poster, pixels: 1200).frame(width: Self.size.width, height: Self.size.width * 1.42).clipped()
                .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .clear, location: 0.3), .init(color: canvas.opacity(0.75), location: 0.72), .init(color: canvas, location: 1)], startPoint: .top, endPoint: .bottom) }
        case .musicPlayer:
            Color.black
            PosterImage(url: samples.songs.first?.cover).frame(width: Self.size.width, height: Self.size.height).blur(radius: 70, opaque: true).overlay(.black.opacity(0.35)).clipped()
        case _ where page.isAboutOne && entry?.dark == true: Color.black
        case .book, .comic, .album, .artist:
            Backdrop()
            PosterImage(url: cover).frame(width: Self.size.width, height: 480).blur(radius: 60, opaque: true).opacity(0.5).clipped()
                .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
        default: Backdrop()
        }
    }
    private var canvas: Color { ColorThemes.shared.current.palette.canvas }
    private var cover: URL? { page == .book || page == .comic ? samples.books.first?.cover : samples.songs.first?.cover }

    @ViewBuilder private var content: some View {
        if let entry {
            if entry.draw == .scene {
                PageScene(project: project, entry: entry.file, source: data, dark: scheme == .dark, safe: Self.safe, freed: {}, night: { night = $0 }, ready: ready, failed: failed)
            } else {
                let scene = stage.file(project, page), part = LayoutSampleParts(page: page, samples: samples)
                let blocks = LayoutBlocks(page: page, project: project, data: data, runner: runner, fills: fills, eager: entry.standard, ownsPage: !entry.standard, stage: scene == nil ? nil : stage, part: part.view)
                ZStack(alignment: .top) {
                    if let scene {
                        Color.black
                        LayoutSceneGround(project: project, page: page, file: scene, data: data, stage: stage)
                    } else if !entry.standard { LayoutBlocks.background(runner, data, project) }
                    if fills { blocks.padding(.top, page == .musicPlayer ? 62 : Self.safe.top - 8).padding(.bottom, page == .musicPlayer ? 34 : 0).padding(.horizontal, page == .musicPlayer ? 24 : 0) }
                    else { ScrollView { blocks.padding(.top, page == .watch ? 292 : Self.safe.top).padding(.horizontal, page == .watch || entry.standard && (page == .album || page == .artist) ? 16 : 0) }.scrollIndicators(.hidden) }
                }
            }
        }
    }
    private var fills: Bool { page == .musicPlayer || entry?.standard == true && (page == .comics || page == .books) }

    // MARK: The phone around it

    private var tab: Int? { [.watchNow: 0, .explore: 1, .music: 2, .comics: 3, .books: 3][page] }
    @ViewBuilder private var chrome: some View {
        VStack(spacing: 0) {
            if page == .watch {
                PosterImage(url: film?.backdrop).frame(width: Self.size.width, height: 226).clipped().overlay { Image(systemName: "play.fill").font(.system(size: 34)).foregroundStyle(.white) }.padding(.top, 54).background(.black)
            }
        }
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "9:41").font(.system(size: 16, weight: .semibold)); Spacer()
                HStack(spacing: 6) { Image(systemName: "cellularbars"); Image(systemName: "wifi"); Image(systemName: "battery.100") }.font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(page == .watch ? .white : .primary)
            .padding(.horizontal, 34).frame(height: 54, alignment: .bottom).padding(.bottom, 6)
            if page != .musicPlayer, page != .watch {
                HStack {
                    if tab == nil { if let back { Button(action: back) { button("chevron.left") }.buttonStyle(.plain).accessibilityLabel(L10n.text("Back")) } else { button("chevron.left") } }
                    Spacer()
                    if tab != nil { button("magnifyingglass") }
                    button("ellipsis")
                }.padding(.horizontal, 16)
            }
            Spacer()
            if let tab {
                HStack(spacing: 0) {
                    ForEach(Array(["play.rectangle.fill", "safari.fill", "music.note", "book.fill", "square.grid.2x2.fill"].enumerated()), id: \.offset) { index, name in
                        Image(systemName: name).font(.system(size: 19)).foregroundStyle(index == tab ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
                            .onTapGesture { let pages: [LayoutProject.Page] = [.watchNow, .explore, .music, .comics]; if index < pages.count { live?(pages[index]) } }
                    }
                }.frame(height: 58).background(dark ? Color(white: 0.13).opacity(0.94) : Color.white.opacity(0.94), in: Capsule()).overlay { Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 0.7) }.padding(.horizontal, 28).padding(.bottom, 22)
            }
        }
    }
    private func button(_ name: String) -> some View { Image(systemName: name).font(.system(size: 17, weight: .medium)).frame(width: 44, height: 44).glassSurface(.regular, in: Circle()) }

    private var player: some View {
        ZStack {
            Color.black
            PosterImage(url: film?.backdrop, pixels: 1600).frame(width: Self.sideways.width, height: Self.sideways.height).clipped()
            SamplePlayer(project: project, title: film?.displayName ?? "", failed: failed, ready: ready).padding(.horizontal, 59).padding(.bottom, 21)
        }
    }
    private struct SamplePlayer: UIViewRepresentable {
        let project: LayoutProject, title: String, failed: @MainActor @Sendable (String) -> Void, ready: @MainActor @Sendable () -> Void
        func makeCoordinator() -> PlayerControlsController { PlayerControlsController(clock: PlayerClock()) }
        func makeUIView(context: Context) -> UIView {
            let controls = context.coordinator
            controls.usesLayouts = true; controls.trying = project
            var state = PlayerLayoutTrial.film
            state.title = PlayerTitleText(name: title); state.upright = false; state.landscapePhone = true; state.showsTags = false
            state.next = .init(title: L10n.text("Next"), busy: false); state.episodes = true; state.fullScreen = false
            let none = AnyView(EmptyView())
            controls.apply(state, leaves: .init(status: none, titleStatus: none, playOn: PlayerLayoutTrial.leaves.playOn, logo: none, tags: none, replay: none))
            Task {
                for _ in 0..<200 where !controls.layoutReady && controls.tryFailure == nil { try? await Task.sleep(for: .milliseconds(10)) }
                if let failure = controls.tryFailure { failed(failure.localizedDescription) } else { controls.view.setNeedsLayout(); ready() }
            }
            return controls.view
        }
        func updateUIView(_ view: UIView, context: Context) {}
        static func dismantleUIView(_ view: UIView, coordinator: PlayerControlsController) { coordinator.stop() }
    }
}

/// The app's own parts and sections with samples in them, for a layout's pictures.
@MainActor struct LayoutSampleParts {
    let page: LayoutProject.Page
    let samples: LayoutSamples
    private var films: [TMDBCatalog.Item] { samples.titles }
    private var film: TMDBCatalog.Item? { films.first }
    private let gutter: CGFloat = 20

    /// The sections of the app's own page.
    static func sections(_ page: LayoutProject.Page) -> [String] {
        switch page {
        case .explore: ["hero", "popular", "nowPlaying", "people", "genres", "upcoming", "trending"]
        case .watchNow: ["hero", "continueWatching", "favorites", "recommendations"]
        case .music: ["continue", "library", "popular", "source", "recent"]
        case .comics, .books: ["shelf"]
        default: []
        }
    }

    func view(_ name: String, _ size: CGFloat?) -> AnyView? {
        switch page {
        case .explore: explore(name)
        case .watchNow: watchNow(name)
        case .detail, .watch: title(name)
        case .music: music(name)
        case .album, .artist: album(name, size)
        case .book, .comic: book(name, size)
        case .comics, .books: name == "shelf" ? AnyView(shelf) : nil
        case .musicPlayer: song(name, size)
        case .player: nil
        }
    }

    private func turned(_ count: Int) -> [TMDBCatalog.Item] { films.isEmpty ? [] : Array(films[(count % films.count)...] + films[..<(count % films.count)]) }
    private func rail(_ title: String, _ items: [TMDBCatalog.Item], wide: Bool = false, progress: Bool = false) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.bold)).padding(.horizontal, gutter)
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 7) {
                        PosterImage(url: wide ? item.backdrop : item.poster).frame(width: wide ? 230 : 124, height: wide ? 130 : 186).clipShape(.rect(cornerRadius: 12))
                            .overlay(alignment: .bottom) { if progress { ProgressView(value: 0.25 + Double(index) * 0.15).tint(.white).padding(10) } }
                        Text(item.displayName).font(.subheadline.weight(.medium)).lineLimit(1)
                        if !wide { Text(item.year.map(String.init) ?? "").font(.caption).foregroundStyle(.secondary) }
                    }.frame(width: wide ? 230 : 124)
                }
            }.padding(.horizontal, gutter).fixedSize().frame(width: LayoutPreview.size.width, alignment: .leading)
        })
    }
    private func hero(_ item: TMDBCatalog.Item?, height: CGFloat) -> AnyView {
        AnyView(PosterImage(url: item?.poster, pixels: 1200).frame(width: LayoutPreview.size.width, height: height).clipped()
            .mask { LinearGradient(stops: [.init(color: .black, location: 0.62), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    Text(item?.displayName ?? "").font(.system(size: 34, weight: .bold)).multilineTextAlignment(.center)
                    Text(facts(item)).font(.system(size: 13)).opacity(0.85)
                    HStack(spacing: 12) {
                        Label(L10n.text("Play"), systemImage: "play.fill").font(.headline).foregroundStyle(.black).padding(.horizontal, 26).frame(height: 46).background(.white, in: Capsule())
                        Image(systemName: "plus").font(.headline).frame(width: 46, height: 46).glassSurface(.regular, in: Circle())
                    }
                }.shadow(color: .black.opacity(0.35), radius: 8).padding(.bottom, 14)
            }
            // Up behind the bars, as the page has it.
            .padding(.top, -112))
    }
    private func facts(_ item: TMDBCatalog.Item?) -> String { [item?.year.map(String.init), item?.genreNames, item?.rating.map { "★ " + String(format: "%.1f", $0) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }

    private func explore(_ name: String) -> AnyView? {
        switch name {
        case "hero": hero(film, height: 640)
        case "people": AnyView(VStack(alignment: .leading, spacing: 12) {
            Text(DiscoverSection.people.title).font(.title2.weight(.bold))
            HStack(spacing: 16) { ForEach(samples.books.prefix(4), id: \.name) { one in VStack(spacing: 6) { AudienceAvatar(person: .init(name: one.author, avatar: nil), size: 78); Text(one.author).font(.caption).lineLimit(1) } } }
        }.padding(.horizontal, gutter))
        case "genres": AnyView(HStack(spacing: 10) { ForEach(films.prefix(3)) { item in
            PosterImage(url: item.backdrop).frame(height: 74).frame(maxWidth: .infinity).overlay(.black.opacity(0.4)).overlay { Text(item.genreNames.split(separator: " ").first.map(String.init) ?? "").font(.subheadline.weight(.bold)).foregroundStyle(.white) }.clipShape(.rect(cornerRadius: 14))
        } }.padding(.horizontal, gutter))
        case "sources", "foot": nil
        default: DiscoverSection(rawValue: name).map { rail($0.title, turned(name.count), wide: name == "upcoming") }
        }
    }
    private func watchNow(_ name: String) -> AnyView? {
        switch name {
        case "hero": hero(films.dropFirst().first, height: 600)
        case "continueWatching": rail(L10n.text("Continue Watching"), turned(2), wide: true, progress: true)
        case "festival", "edit": nil
        default: HomeSection(rawValue: name).map { rail($0.title, turned(name.count)) }
        }
    }
    /// A title's page and a source's video.
    private func title(_ name: String) -> AnyView? {
        let inset = page == .watch ? 0 : gutter
        switch name {
        case "art": return AnyView(Color.clear.frame(height: 270))
        case "top", "Heading", "heading", "title": return AnyView(VStack(alignment: page == .watch ? .leading : .center, spacing: 8) {
            Text(film?.displayName ?? "").font(.system(size: page == .watch ? 22 : 38, weight: .bold)).multilineTextAlignment(.center)
            if name != "title" { Text(facts(film)).font(.system(size: 13)).opacity(0.85) }
        }.frame(maxWidth: .infinity, alignment: page == .watch ? .leading : .center).padding(.horizontal, inset))
        case "facts": return AnyView(Text(facts(film)).font(.system(size: 13)).opacity(0.85))
        case "Actions", "actions": return AnyView(HStack(spacing: 12) {
            Label(L10n.text("Play"), systemImage: "play.fill").font(.headline).foregroundStyle(Brand.onAccent).frame(maxWidth: .infinity).frame(height: 48).background(Brand.accent, in: Capsule())
            ForEach(["heart", "arrow.down"], id: \.self) { Image(systemName: $0).font(.headline).frame(width: 48, height: 48).glassSurface(.regular, in: Circle()) }
        }.padding(.horizontal, inset))
        case "Overview", "overview": return AnyView(Text(film?.displayOverview ?? LayoutSamples.overview).font(.system(size: 14)).lineSpacing(2).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, name == "overview" ? 0 : inset))
        case "Ratings", "ratings": return AnyView(HStack(spacing: 16) { Label("7.6", systemImage: "star.fill"); Label("82%", systemImage: "hand.thumbsup.fill") }.font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity))
        case "Episodes", "episodes": return AnyView(VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Episodes")).font(.title3.weight(.bold))
            HStack(spacing: 12) { ForEach(Array(turned(3).prefix(3).enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 6) {
                    PosterImage(url: item.backdrop).frame(width: 168, height: 95).clipShape(.rect(cornerRadius: 10)); Text(L10n.text("Episode %lld", index + 1)).font(.caption.weight(.semibold))
                }
            } }.fixedSize().frame(width: LayoutPreview.size.width - 40, alignment: .leading)
        }.padding(.horizontal, inset))
        case "Cast", "cast": return explore("people")
        case "Related", "related": return rail(L10n.text("Related"), turned(5))
        case "Stills", "stills": return rail(L10n.text("Stills"), turned(4), wide: true)
        default: return nil
        }
    }
    private func songs(_ count: Int, numbered: Bool = false) -> some View {
        VStack(spacing: 14) { ForEach(Array(samples.songs.prefix(count).enumerated()), id: \.offset) { index, song in
            HStack(spacing: 12) {
                if numbered { Text("\(index + 1)").font(.subheadline).foregroundStyle(.secondary).frame(width: 22) } else { PosterImage(url: song.cover).frame(width: 46, height: 46).clipShape(.rect(cornerRadius: 8)) }
                VStack(alignment: .leading, spacing: 2) { Text(song.name).font(.body.weight(.medium)); Text(song.author).font(.caption).foregroundStyle(.secondary) }
                Spacer(); Image(systemName: "heart").foregroundStyle(.secondary)
            }
        } }
    }
    private func records(_ title: String, _ from: Int, inset: CGFloat) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.weight(.bold))
            HStack(alignment: .top, spacing: 14) { ForEach(samples.songs.dropFirst(from).prefix(4), id: \.name) { one in
                VStack(alignment: .leading, spacing: 5) { PosterImage(url: one.cover).frame(width: 148, height: 148).clipShape(.rect(cornerRadius: 12)); Text(one.name).font(.subheadline.weight(.medium)); Text(one.author).font(.caption).foregroundStyle(.secondary) }.frame(width: 148, alignment: .leading)
            } }.fixedSize().frame(width: LayoutPreview.size.width - inset * 2, alignment: .leading)
        }.padding(.horizontal, inset).padding(.bottom, 28))
    }
    private func music(_ name: String) -> AnyView? {
        switch name {
        case "continue": AnyView(HStack(spacing: 14) {
            PosterImage(url: samples.songs.first?.cover).frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) { Text(samples.songs.first?.name ?? "").font(.headline); Text(samples.songs.first?.author ?? "").font(.subheadline).foregroundStyle(.secondary) }
            Spacer(); Image(systemName: "play.fill").font(.title2)
        }.padding(12).glassSurface(.regular, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, gutter).padding(.bottom, 20))
        case "library": AnyView(HStack(spacing: 10) { ForEach(["heart.fill", "music.note.list", "opticaldisc", "mic"], id: \.self) { Image(systemName: $0).font(.title3).frame(maxWidth: .infinity).frame(height: 56).glassSurface(.regular, in: RoundedRectangle(cornerRadius: 16)) } }.padding(.horizontal, gutter).padding(.bottom, 28))
        case "popular": records(L10n.text("Popular Songs on Yingxia"), 1, inset: gutter)
        case "source": records(L10n.text("Top Charts"), 3, inset: gutter)
        case "recent": AnyView(VStack(alignment: .leading, spacing: 14) { Text(L10n.text("Recently Played")).font(.title2.weight(.bold)); songs(5) }.padding(.horizontal, gutter))
        default: nil
        }
    }
    private func square(_ url: URL?, _ size: CGFloat, round: Bool = false) -> some View {
        PosterImage(url: url).frame(width: size, height: size).clipShape(.rect(cornerRadius: round ? size / 2 : size * 0.06)).shadow(color: .black.opacity(0.3), radius: 14, y: 8)
    }
    private func album(_ name: String, _ size: CGFloat?) -> AnyView? {
        let first = samples.songs.first, artist = page == .artist
        let words = VStack(alignment: .leading, spacing: 5) {
            Text(artist ? first?.author ?? "" : first?.name ?? "").font(.title.weight(.bold))
            Text(artist ? MusicCount.songs(48) : first?.author ?? "").font(.subheadline).foregroundStyle(.secondary)
        }
        let buttons = HStack(spacing: 10) {
            Label(L10n.text("Play"), systemImage: "play.fill").font(.headline).foregroundStyle(Brand.onAccent).padding(.horizontal, 22).frame(height: 44).background(Brand.accent, in: Capsule())
            Label(L10n.text("Shuffle"), systemImage: "shuffle").font(.headline).padding(.horizontal, 18).frame(height: 44).glassSurface(.regular, in: Capsule())
        }
        switch name {
        case "header": return AnyView(VStack(alignment: .leading, spacing: 18) { HStack(spacing: 20) { square(first?.cover, 150, round: artist); words }; buttons }.padding(.bottom, 24))
        case "Artwork": return AnyView(square(first?.cover, size ?? 150, round: artist))
        case "Heading": return AnyView(words.frame(maxWidth: .infinity, alignment: .leading))
        case "Actions": return AnyView(buttons)
        case "songs", "Songs": return AnyView(songs(8, numbered: !artist).padding(.bottom, 24))
        case "related", "Related", "albums", "Albums": return records(L10n.text("Albums"), 2, inset: 0)
        default: return nil
        }
    }
    private func book(_ name: String, _ size: CGFloat?) -> AnyView? {
        let one = samples.books.first, section = name.first?.isLowercase == true
        func inset(_ view: some View) -> AnyView { AnyView(view.padding(.horizontal, section ? gutter : 0)) }
        switch name {
        case "book", "Book":
            let width = size ?? 185
            return inset(PosterImage(url: one?.cover).frame(width: width, height: width * 1.5).clipShape(.rect(cornerRadius: 6)).shadow(color: .black.opacity(0.4), radius: 18, x: 6, y: 14).frame(maxWidth: section ? .infinity : nil).padding(.vertical, section ? 18 : 0))
        case "heading", "Heading": return inset(VStack(alignment: .leading, spacing: 7) {
            Text(one?.name ?? "").font(.system(.title, design: .serif, weight: .bold)); Text(one?.author ?? "").font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading))
        case "actions", "Actions": return inset(HStack(spacing: 12) {
            Label(L10n.text("Read"), systemImage: "book.fill").font(.headline).foregroundStyle(Brand.onAccent).frame(maxWidth: .infinity).frame(height: 48).background(Brand.accent, in: Capsule())
            Image(systemName: "heart").font(.headline).frame(width: 48, height: 48).glassSurface(.regular, in: Circle())
        }.padding(.top, section ? 18 : 0))
        case "about", "Overview": return inset(Text(LayoutSamples.overview).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, section ? 20 : 0))
        case "Contents": return AnyView(HStack { Text(L10n.text("Chapters")).font(.headline); Spacer(); Text("24").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }.padding(16).background(.primary.opacity(0.07), in: .rect(cornerRadius: 16)))
        case "chapters", "Chapters": return inset(VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Chapters")).font(.title3.weight(.bold))
            ForEach(4..<10, id: \.self) { index in HStack { Text(L10n.text("Chapter %lld", index)); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }.font(.subheadline).padding(.vertical, 5) }
        })
        default: return nil
        }
    }
    private var shelf: some View {
        VStack(spacing: 24) {
            ForEach(0..<3, id: \.self) { row in
                VStack(spacing: 0) {
                    HStack(alignment: .bottom, spacing: 18) { ForEach(samples.books.dropFirst(row * 3).prefix(3), id: \.name) { PosterImage(url: $0.cover).frame(width: 104, height: 156).clipShape(.rect(cornerRadius: 4)).shadow(color: .black.opacity(0.35), radius: 8, y: 6) } }
                    RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.14)).frame(height: 10)
                }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, gutter).padding(.top, 20)
    }
    /// What is playing, over the whole screen.
    private func song(_ name: String, _ size: CGFloat?) -> AnyView? {
        let one = samples.songs.first
        func icon(_ name: String, _ size: CGFloat) -> some View { Image(systemName: name).font(.system(size: size, weight: .semibold)) }
        let scrubber = VStack(spacing: 6) {
            Capsule().fill(.white.opacity(0.25)).frame(height: 6).overlay(alignment: .leading) { GeometryReader { Capsule().fill(.white).frame(width: $0.size.width * 0.38) } }
            HStack { Text(verbatim: "1:22"); Spacer(); Text(verbatim: "-2:14") }.font(.caption2.weight(.medium)).monospacedDigit().opacity(0.7)
        }
        let transport = HStack { Spacer(); icon("backward.fill", 30); Spacer(); icon("pause.fill", 46); Spacer(); icon("forward.fill", 30); Spacer() }
        let options = HStack { ForEach(["shuffle", "quote.bubble", "airplayaudio", "list.bullet", "repeat"], id: \.self) { icon($0, 18).frame(maxWidth: .infinity) } }.opacity(0.8)
        switch name {
        case "space": return AnyView(Spacer(minLength: 12))
        case "cover", "Artwork": return AnyView(Color.clear.aspectRatio(1, contentMode: .fit).overlay { PosterImage(url: one?.cover, pixels: 1000) }.clipShape(.rect(cornerRadius: 14)).shadow(color: .black.opacity(0.4), radius: 24, y: 14).frame(maxWidth: size))
        case "heading", "Heading": return AnyView(HStack {
            VStack(alignment: .leading, spacing: 3) { Text(one?.name ?? "").font(.title3.weight(.bold)); Text(one?.author ?? "").font(.title3).foregroundStyle(.secondary) }
            Spacer(); icon("heart", 20); icon("ellipsis", 20).padding(.leading, 14)
        })
        case "controls": return AnyView(VStack(spacing: 26) { scrubber; transport; options }.padding(.top, 18))
        case "Scrubber": return AnyView(scrubber)
        case "Transport": return AnyView(transport)
        case "Options": return AnyView(options)
        case "PlayPause": return AnyView(icon("pause.fill", (size ?? 60) * 0.6))
        case "Previous": return AnyView(icon("backward.fill", (size ?? 44) * 0.6))
        case "Next": return AnyView(icon("forward.fill", (size ?? 44) * 0.6))
        case "Shuffle": return AnyView(icon("shuffle", (size ?? 44) * 0.45))
        case "Repeat": return AnyView(icon("repeat", (size ?? 44) * 0.45))
        case "Favorite": return AnyView(icon("heart", (size ?? 44) * 0.5))
        case "Menu": return AnyView(icon("ellipsis", (size ?? 44) * 0.5))
        default: return nil
        }
    }
}
#endif
