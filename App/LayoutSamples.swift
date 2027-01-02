#if os(iOS)
import SwiftUI
import TVCore

/// What the pictures of a layout are full of: well-known films, series, albums, novels and comics with their own pictures, the
/// same for everyone. So a layout looks as it does in use, and a published one never says what its maker watches, reads or listens to.
@MainActor @Observable final class LayoutSamples {
    static let shared = LayoutSamples()
    private(set) var ready = false
    /// The pictures are there, not drawn.
    @ObservationIgnored private(set) var real = false
    @ObservationIgnored private(set) var titles: [TMDBCatalog.Item] = []
    /// What TMDB says of them, by `Item.key`.
    @ObservationIgnored private(set) var details: [String: TMDBMatch.Details] = [:]
    @ObservationIgnored private(set) var books: [Work] = []
    @ObservationIgnored private(set) var comics: [Work] = []
    @ObservationIgnored private(set) var songs: [Work] = []
    @ObservationIgnored private(set) var singer: URL?
    /// The first singer's own songs and albums.
    @ObservationIgnored private(set) var hits: [PageData.Row] = []
    @ObservationIgnored private(set) var albums: [Work] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    /// When the pictures last couldn't be had: every page of a layout asks, and only the first waits for them again.
    @ObservationIgnored private var missed: Date?
    struct Work { let name: String, author: String, album: String; var cover: URL? }

    /// A series first: its page has episodes. The first two fill a whole screen.
    private static let films: [(type: TMDBMatch.MediaType, id: Int)] = [(.tv, 209867), (.movie, 313369), (.movie, 129), (.movie, 157336), (.tv, 204541), (.movie, 693134), (.movie, 569094), (.movie, 372058), (.movie, 120467), (.movie, 508883), (.movie, 1022789), (.tv, 126308)]
    /// Known without a network, for a device that has none.
    private static var names: [String] { chinese ? ["葬送的芙莉莲", "爱乐之城", "千与千寻", "星际穿越", "三体", "沙丘2", "你的名字。", "布达佩斯大饭店"] : ["Frieren", "La La Land", "Spirited Away", "Interstellar", "Three-Body", "Dune: Part Two", "Your Name.", "The Grand Budapest Hotel"] }
    private static var chinese: Bool { L10n.resolvedLanguage().hasPrefix("zh") }
    private typealias Known = (chinese: String, author: String, english: String, writer: String, cover: String)
    private static let novels: [Known] = [
        ("三体", "刘慈欣", "The Three-Body Problem", "Liu Cixin", "da/52/9585_ZhcrW"), ("小王子", "圣埃克苏佩里", "The Little Prince", "Antoine de Saint-Exupéry", "ba/53/11333_y9b87"),
        ("哈利·波特与魔法石", "J.K. 罗琳", "Harry Potter and the Philosopher's Stone", "J.K. Rowling", "e9/f4/78309_G6yH6"), ("白夜行", "东野圭吾", "Journey Under the Midnight Sun", "Keigo Higashino", "14/58/6686_zXCXz"),
        ("夏洛的网", "E.B. 怀特", "Charlotte's Web", "E.B. White", "34/b4/123570_kKG8G"), ("解忧杂货店", "东野圭吾", "The Miracles of the Namiya General Store", "Keigo Higashino", "42/11/177164_jp"),
        ("狼与香辛料", "支仓冻砂", "Spice and Wolf", "Isuna Hasekura", "22/fb/870_R96q5"), ("魔戒：护戒使者", "J.R.R. 托尔金", "The Fellowship of the Ring", "J.R.R. Tolkien", "9b/30/113239_lLE3Y"),
        ("海边的卡夫卡", "村上春树", "Kafka on the Shore", "Haruki Murakami", "81/fa/127719_lleeU"),
        ("银河英雄传说", "田中芳树", "Legend of the Galactic Heroes", "Yoshiki Tanaka", "2d/6c/507_GdFf8"), ("人间失格", "太宰治", "No Longer Human", "Osamu Dazai", "02/34/2176_2866n"), ("雪国", "川端康成", "Snow Country", "Yasunari Kawabata", "1a/12/366887_6e7e8")]
    private static let manga: [Known] = [
        ("灌篮高手", "井上雄彦", "Slam Dunk", "Takehiko Inoue", "92/46/18462_30u1i"), ("葬送的芙莉莲", "山田钟人 / 阿部司", "Frieren: Beyond Journey's End", "Kanehito Yamada / Tsukasa Abe", "a1/bd/305429_axzF3"),
        ("间谍过家家", "远藤达哉", "Spy × Family", "Tatsuya Endo", "c6/ab/279379_Bjc7O"), ("四月是你的谎言", "新川直司", "Your Lie in April", "Naoshi Arakawa", "f9/dd/61573_5bNDJ"),
        ("迷宫饭", "九井谅子", "Delicious in Dungeon", "Ryoko Kui", "3b/19/105206_7e2mV"), ("夏目友人帐", "绿川幸", "Natsume's Book of Friends", "Yuki Midorikawa", "c0/4c/3821_0rC5R"),
        ("蓝色时期", "山口飞翔", "Blue Period", "Tsubasa Yamaguchi", "b7/c1/217833_7wZfN"), ("宝石之国", "市川春子", "Land of the Lustrous", "Haruko Ichikawa", "cd/15/111590_6I31s"),
        ("排球少年!!", "古馆春一", "Haikyu!!", "Haruichi Furudate", "a0/1e/42232_ZkW8w"),
        ("航海王", "尾田荣一郎", "One Piece", "Eiichiro Oda", "15/e1/3510_pWiY9"), ("棋魂", "堀田由美 / 小畑健", "Hikaru no Go", "Yumi Hotta / Takeshi Obata", "01/88/1195_2NGKP"), ("海街日记", "吉田秋生", "Umimachi Diary", "Akimi Yoshida", "42/d1/39736_4md45")]
    private static var tracks: [(name: String, artist: String, album: String, cover: String)] {
        chinese ? [("晴天", "周杰伦", "叶惠美", "Music115/v4/45/8a/e4/458ae484-dc8b-5683-ce04-8d2948346462/JAY.jpg"), ("红豆", "王菲", "唱游", "Music125/v4/58/0e/51/580e517e-69a0-decc-96a4-b39fee54945c/Untitled.jpg"),
                   ("还是会寂寞", "陈绮贞", "还是会寂寞", "Music19/v4/e0/0e/ae/e00eaefb-5737-4833-69c9-93be29dc1c6d/mzm.nshgqvxy.jpg"), ("富士山下", "陈奕迅", "What's Going On...?", "Music116/v4/03/11/bf/0311bf1b-3b72-6b4f-6f24-499a0ad14419/23UM1IM63624.rgb.jpg"),
                   ("突然好想你", "五月天", "后青春期的诗", "Music69/v4/fd/ba/9e/fdba9e89-6336-d3e4-ee00-94184f9a5c2c/BD0016-_-.jpg"), ("遇见", "孙燕姿", "The Moment", "Music/v4/89/94/5f/89945f98-114b-b665-926a-c1f547a07e88/825646522392.jpg"),
                   ("消愁", "毛不易", "平凡的一天", "Music126/v4/09/71/70/09717058-6e6d-b1a2-5bd0-dc8932d76f2a/4894944725954.jpg"), ("贝加尔湖畔", "李健", "依然", "Music125/v4/cb/ef/1b/cbef1b34-5425-a061-287e-73ad2d4f5f32/825646234288.jpg")]
            : [("Yellow", "Coldplay", "Parachutes", "Music221/v4/f5/93/8c/f5938c49-964c-31d1-4b33-78b634f71fb7/190295978075.jpg"), ("BIRDS OF A FEATHER", "Billie Eilish", "HIT ME HARD AND SOFT", "Music211/v4/92/9f/69/929f69f1-9977-3a44-d674-11f70c852d1b/24UMGIM36186.rgb.jpg"),
               ("Get Lucky", "Daft Punk", "Random Access Memories", "Music115/v4/e8/43/5f/e8435ffa-b6b9-b171-40ab-4ff3959ab661/886443919266.jpg"), ("cardigan", "Taylor Swift", "folklore", "Music125/v4/ca/f3/67/caf367a5-2cf6-6b2e-a891-97dc57b19f08/20UMGIM64216.rgb.jpg"),
               ("Shape of You", "Ed Sheeran", "÷", "Music115/v4/15/e6/e8/15e6e8a4-4190-6a8b-86c3-ab4a51b88288/190295851286.jpg"), ("Levitating", "Dua Lipa", "Future Nostalgia", "Music116/v4/6c/11/d6/6c11d681-aa3a-d59e-4c2e-f77e181026ab/190295092665.jpg"),
               ("Hello", "Adele", "25", "Music116/v4/08/8c/24/088c2405-2e33-801b-5c38-e967f2c01e69/191404113974.png"), ("Weird Fishes / Arpeggi", "Radiohead", "In Rainbows", "Music126/v4/dd/50/c7/dd50c790-99ac-d3d0-5ab8-e3891fb8fd52/634904032463.png")]
    }
    /// The first song's album, in its order.
    private static var album: [String] {
        chinese ? ["以父之名", "懦夫", "晴天", "三年二班", "东风破", "你听得到", "同一种调调", "她的睫毛", "爱情悬崖", "梯田", "双刀"]
            : ["Don't Panic", "Shiver", "Spies", "Sparks", "Yellow", "Trouble", "Parachutes", "High Speed", "We Never Change", "Everything's Not Lost"]
    }
    static var overview: String { L10n.text("What this title is about stands here, in a few lines, as on every title's page.") }
    /// What the first novel and the first comic are about.
    static func about(comic: Bool) -> String {
        if comic { return chinese ? ContentText.display("不良少年樱木花道对晴子一见钟情，为了她加入湘北高中篮球队。从连运球都不会的门外汉开始，他和流川枫、赤木、三井、宫城一起，向全国大赛发起挑战。") : "Hanamichi Sakuragi joins the Shohoku basketball team to impress a girl, without knowing how to dribble. Then he falls for the game itself." }
        return chinese ? ContentText.display("一个来自宇宙深处的信号，改变了人类的命运。纳米科学家汪淼走进神秘的网络游戏“三体”，一步步接近一个正在靠近地球的文明。") : "A signal sent into space is answered. Decades later, a scientist enters a strange virtual world and learns who is on the way."
    }
    /// People who watch it too, and what they say.
    static var viewers: [(name: String, note: String)] {
        chinese ? [("晚风", "画面太美了，每一帧都想截图。"), ("Momo", "看到最后还是哭了，音乐一响就忍不住。"), ("阿青", "二刷才发现前面埋了那么多细节。"), ("Leo", "周末和家里人一起看的，都很喜欢。"), ("小满", "节奏很舒服，慢慢看最好。")].map { (ContentText.display($0.0), ContentText.display($0.1)) }
            : [("Mia", "Every frame could hang on a wall."), ("Leo", "The music got me in the end. Again."), ("June", "Even better the second time."), ("Sam", "Watched it with the whole family."), ("Noor", "Slow in the best way.")]
    }

    /// Fetches the pictures, once; what can't be had is drawn.
    func prepare() async {
        if let missed, missed.timeIntervalSinceNow > -60 { return }
        if work == nil {
            work = Task {
                let chinese = Self.chinese
                func known(_ all: [Known]) -> [Work] { all.map { Work(name: chinese ? ContentText.display($0.chinese) : $0.english, author: chinese ? ContentText.display($0.author) : $0.writer, album: "", cover: URL(string: "https://lain.bgm.tv/pic/cover/l/\($0.cover).jpg")) } }
                let tracks = Self.tracks.map { Work(name: ContentText.display($0.name), author: ContentText.display($0.artist), album: ContentText.display($0.album), cover: URL(string: "https://is1-ssl.mzstatic.com/image/thumb/\($0.cover)/800x800bb.jpg")) }
                async let novels = Self.covered(known(Self.novels), CGSize(width: 240, height: 360)), manga = Self.covered(known(Self.manga), CGSize(width: 240, height: 360)), music = Self.covered(tracks, CGSize(width: 300, height: 300))
                let name = Self.tracks[0].artist
                async let star = Self.within(6) { await AppleMusicCatalog.shared.artist(named: name) }
                let found = await Self.fetched(Self.films)
                let (novel, comic, song) = await (novels, manga, music)
                books = novel.works; comics = comic.works; songs = song.works
                let sings = await star ?? nil
                singer = AppleMusicCatalog.artwork(sings?.artwork, side: 800)
                albums = (sings?.albums ?? []).filter { $0.artwork != nil }.prefix(6).map { Work(name: "", author: songs.first?.author ?? "", album: ContentText.display($0.title), cover: AppleMusicCatalog.artwork($0.artwork, side: 800)) }
                hits = (sings?.topSongs ?? []).filter { $0.artwork != nil }.prefix(10).map { .init(name: ContentText.display($0.title), artist: songs.first?.author ?? "", album: ContentText.display($0.album ?? ""), duration: $0.duration, poster: AppleMusicCatalog.artwork($0.artwork, side: 800)) }
                details = Dictionary(found.map { ($0.item.key, $0.details) }) { first, _ in first }
                titles = found.count > 5 ? found.map(\.item) : Self.names.enumerated().map { index, name in
                    TMDBCatalog.Item(id: -1 - index, mediaType: .movie, name: name, originalName: name, year: 2020, overview: Self.overview, poster: Self.drawn(name, nil, CGSize(width: 240, height: 360)),
                                     backdrop: Self.drawn(name, nil, CGSize(width: 480, height: 270)), rating: 7.6, genreIDs: [16, 12], date: nil)
                }
                let more = titles.prefix(2).flatMap { [hero($0), details[$0.key]?.logo] } + cast.map(\.profile) + episodes.map(\.still) + [singer] + albums.map(\.cover) + hits.map(\.poster)
                let posters = (titles.flatMap { [$0.poster, $0.backdrop] } + more).compactMap { $0 }, logos = titles.prefix(2).compactMap { details[$0.key]?.logo }
                // Still coming in, they were half there in the pictures.
                let all: Void? = await Self.within(8) {
                    await withTaskGroup(of: Void.self) { group in
                        for url in posters { group.addTask { await PosterImage.fetch(url) } }
                        for url in logos { group.addTask { _ = await TMDBArtwork.load(url, maxPixels: 900) } }
                    }
                }
                ready = true; real = all != nil && found.count > 5 && novel.drawn + comic.drawn + song.drawn < 9
                // Without a network they were drawn: the pictures are asked for again a while later.
                missed = real ? nil : .now
                if !real { work = nil }
            }
        }
        await work?.value
    }
    /// What `job` gives, or nil after that many seconds. A server that can't be reached held every picture back for minutes
    /// (#11955); what comes in later is kept for the next time.
    private nonisolated static func within<T: Sendable>(_ seconds: Double, _ job: @escaping @Sendable () async -> T) async -> T? {
        let (first, send) = AsyncStream.makeStream(of: T?.self)
        Task { send.yield(await job()); send.finish() }
        let limit = Task { try await Task.sleep(for: .seconds(seconds)); send.yield(nil); send.finish() }
        defer { limit.cancel() }
        for await one in first { return one }
        return nil
    }
    private static func fetched(_ wanted: [(type: TMDBMatch.MediaType, id: Int)]) async -> [(item: TMDBCatalog.Item, details: TMDBMatch.Details)] {
        let found = await withTaskGroup(of: (Int, TMDBMatch.Details?).self) { group in
            for (place, one) in wanted.enumerated() { group.addTask { (place, await within(6) { try? await TMDBMatch.details(one.type, id: one.id, season: place == 0 ? 1 : nil) } ?? nil) } }
            var all: [Int: TMDBMatch.Details] = [:]
            for await (place, one) in group { all[place] = one }
            return all
        }
        return wanted.indices.compactMap { place in
            guard let one = found[place], one.poster != nil else { return nil }
            return (TMDBCatalog.Item(id: one.id, mediaType: one.mediaType, name: one.name, originalName: one.originalName, year: one.year, overview: one.overview, poster: one.poster, backdrop: one.backdrop, rating: one.rating,
                                     genreIDs: (one.genreItems ?? []).map(\.id), date: one.date, ratings: one.ratings), one)
        }
    }
    /// The works with the covers that could be had, the others drawn, and how many those are.
    private static func covered(_ works: [Work], _ size: CGSize) async -> (works: [Work], drawn: Int) {
        let had = await withTaskGroup(of: Int?.self) { group in
            for (place, one) in works.enumerated() { if let url = one.cover { group.addTask { await within(6) { await PosterImage.has(url) } == true ? place : nil } } }
            var all: Set<Int> = []
            for await place in group { if let place { all.insert(place) } }
            return all
        }
        return (works.enumerated().map { place, one in had.contains(place) ? one : Work(name: one.name, author: one.author, album: one.album, cover: drawn(one.name, size.width == size.height ? nil : one.author, size)) }, works.count - had.count)
    }
    /// A picture as its own address. The scene alone when there is no author to print.
    private static func drawn(_ title: String, _ author: String?, _ size: CGSize) -> URL? {
        let renderer = ImageRenderer(content: DrawnCover(title: title, author: author ?? "", wordless: author == nil).frame(width: size.width, height: size.height))
        renderer.scale = 2; renderer.isOpaque = true
        return renderer.uiImage?.jpegData(compressionQuality: 0.8).flatMap { URL(string: "data:image/jpeg;base64," + $0.base64EncodedString()) }
    }
    /// A title's picture without words on it, for where its name stands over it, as the app's own pages take it.
    func hero(_ item: TMDBCatalog.Item?) -> URL? {
        guard let item else { return nil }
        return details[item.key]?.heroPoster.flatMap { URL(string: $0.absoluteString.replacingOccurrences(of: "/t/p/original/", with: "/t/p/w1280/")) } ?? item.poster
    }
    /// The titles as a page's script gets them: the two that fill a screen without words on their pictures.
    var staged: [TMDBCatalog.Item] {
        titles.enumerated().map { place, one in
            guard place < 2 else { return one }
            return TMDBCatalog.Item(id: one.id, mediaType: one.mediaType, name: one.name, originalName: one.originalName, year: one.year, overview: one.overview, poster: hero(one), backdrop: one.backdrop, rating: one.rating, genreIDs: one.genreIDs, date: one.date, ratings: one.ratings)
        }
    }
    /// Of the first title.
    private var first: TMDBMatch.Details? { titles.first.flatMap { details[$0.key] } }
    var cast: [TMDBMatch.Person] { Array((first?.cast ?? []).filter { $0.profile != nil }.prefix(8)) }
    var episodes: [TMDBMatch.EpisodeInfo] { Array((first?.season?.episodes ?? []).filter { $0.still != nil }.prefix(8)) }
    var stills: [URL] { first?.stills ?? [] }
    func minutes(_ item: TMDBCatalog.Item?) -> Double { item.flatMap { details[$0.key]?.runtime }.flatMap { $0 > 0 ? $0 : nil } ?? (item?.mediaType == .tv ? 24 : 110) }

    func rows(_ count: Int = 8) -> [PageData.Row] {
        songs.prefix(count).enumerated().map { .init(name: $1.name, artist: $1.author, album: $1.album, duration: Double(215 + $0 * 17 % 60), poster: $1.cover, current: $0 == 0) }
    }
    /// The songs of the first one's album.
    func albumRows() -> [PageData.Row] {
        guard let song = songs.first else { return [] }
        return Self.album.enumerated().map { .init(name: ContentText.display($1), artist: song.author, album: song.album, duration: Double(215 + $0 * 23 % 90), poster: song.cover, current: ContentText.display($1) == song.name) }
    }
    func artistRows() -> [PageData.Row] { hits.count > 4 ? hits : albumRows() }
    static func chapters(_ count: Int = 24) -> [PageData.Row] { (1...count).map { .init(name: L10n.text("Chapter %lld", $0), read: $0 < 4, current: $0 == 4) } }
    func volumes(comics: Bool) -> [PageData.Volume] {
        (comics ? self.comics : books).enumerated().map { index, one in
            let read = 4 + index * 17 % 80
            return .init(id: "sample/\(index)", name: one.name, author: one.author, poster: one.cover, read: read, total: 90, progress: Double(read) / 90, fresh: index % 3 == 1 ? 2 : 0, started: index < 6, place: L10n.text("Chapter %lld", read))
        }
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
    /// The sides of a music player's page without a scene.
    static let playerMargin: CGFloat = 24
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
            PosterImage(url: samples.hero(film), pixels: 1200).frame(width: Self.size.width, height: Self.size.width * 1.42).clipped()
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
    private var cover: URL? { page == .comic ? samples.comics.first?.cover : page == .book ? samples.books.first?.cover : samples.songs.first?.cover }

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
                    if fills { blocks.padding(.top, page == .musicPlayer ? 62 : Self.safe.top - 8).padding(.bottom, page == .musicPlayer ? 34 : 0).padding(.horizontal, page == .musicPlayer && scene == nil ? Self.playerMargin : 0) }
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
        }.clipped()
    }
    private struct SamplePlayer: UIViewRepresentable {
        let project: LayoutProject, title: String, failed: @MainActor @Sendable (String) -> Void, ready: @MainActor @Sendable () -> Void
        func makeCoordinator() -> PlayerControlsController { PlayerControlsController(clock: PlayerClock(position: 512, duration: 1470)) }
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
            Text(title).font(.title2.weight(.bold)).padding(.horizontal, page == .watch ? 0 : gutter)
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 7) {
                        PosterImage(url: wide ? item.backdrop : item.poster).frame(width: wide ? 230 : 124, height: wide ? 130 : 186).clipShape(.rect(cornerRadius: 12))
                            .overlay(alignment: .bottom) { if progress { ProgressView(value: 0.25 + Double(index) * 0.15).tint(.white).padding(10) } }
                        Text(item.displayName).font(.subheadline.weight(.medium)).lineLimit(1)
                        if !wide { Text(item.year.map(String.init) ?? "").font(.caption).foregroundStyle(.secondary) }
                    }.frame(width: wide ? 230 : 124)
                }
            }.padding(.horizontal, page == .watch ? 0 : gutter).fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        })
    }
    private func hero(_ item: TMDBCatalog.Item?, height: CGFloat) -> AnyView {
        AnyView(PosterImage(url: samples.hero(item), pixels: 1200).frame(width: LayoutPreview.size.width, height: height).clipped()
            .mask { LinearGradient(stops: [.init(color: .black, location: 0.62), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    lettering(item, 34)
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
    private func lettering(_ item: TMDBCatalog.Item?, _ size: CGFloat) -> some View { Lettering(name: item?.displayName ?? "", logo: item.flatMap { samples.details[$0.key]?.logo }, size: size) }
    /// The title's own lettering, as the app's pages show it; it is made for dark pictures.
    private struct Lettering: View {
        let name: String, logo: URL?, size: CGFloat
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            if let logo, scheme == .dark { TMDBArtwork(url: logo, maxPixels: 900, fill: false).frame(width: 260, height: 96) }
            else { Text(name).font(.system(size: size, weight: .bold)).multilineTextAlignment(.center) }
        }
    }
    private func facts(_ item: TMDBCatalog.Item?) -> String { [item?.year.map(String.init), item?.genreNames, item?.rating.map { "★ " + String(format: "%.1f", $0) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }

    private func explore(_ name: String) -> AnyView? {
        switch name {
        case "hero": hero(film, height: 640)
        case "people": people(DiscoverSection.people.title)
        case "genres": AnyView(HStack(spacing: 10) { ForEach(films.prefix(3)) { item in
            PosterImage(url: item.backdrop).frame(height: 74).frame(maxWidth: .infinity).overlay(.black.opacity(0.4)).overlay { Text(item.genreNames.split(separator: " ").first.map(String.init) ?? "").font(.subheadline.weight(.bold)).foregroundStyle(.white) }.clipShape(.rect(cornerRadius: 14))
        } }.padding(.horizontal, gutter))
        case "sources", "foot": nil
        default: DiscoverSection(rawValue: name).map { rail($0.title, turned(name.count), wide: name == "upcoming") }
        }
    }
    private func people(_ title: String) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.bold))
            HStack(alignment: .top, spacing: 16) { ForEach(samples.cast.prefix(6), id: \.name) { one in
                VStack(spacing: 6) { PosterImage(url: one.profile, symbol: "person.fill").frame(width: 78, height: 78).clipShape(Circle()); Text(ContentText.display(one.name)).font(.caption).lineLimit(1) }.frame(width: 84)
            } }.fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, page == .watch ? 0 : gutter))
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
            if page == .watch { Text(film?.displayName ?? "").font(.system(size: 22, weight: .bold)) } else { lettering(film, 38) }
            if name != "title" { Text(facts(film)).font(.system(size: 13)).opacity(0.85) }
        }.frame(maxWidth: .infinity, alignment: page == .watch ? .leading : .center).padding(.horizontal, inset))
        case "facts": return AnyView(Text(facts(film)).font(.system(size: 13)).opacity(0.85))
        case "Actions", "actions": return AnyView(HStack(spacing: 12) {
            Label(L10n.text("Play"), systemImage: "play.fill").font(.headline).foregroundStyle(Brand.onAccent).frame(maxWidth: .infinity).frame(height: 48).background(Brand.accent, in: Capsule())
            ForEach(["heart", "arrow.down"], id: \.self) { Image(systemName: $0).font(.headline).frame(width: 48, height: 48).glassSurface(.regular, in: Circle()) }
        }.padding(.horizontal, inset))
        case "Overview", "overview": return AnyView(Text(film?.displayOverview ?? LayoutSamples.overview).font(.system(size: 14)).lineSpacing(2).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, name == "overview" ? 0 : inset))
        case "Ratings", "ratings": return AnyView(HStack(spacing: 16) { Label(String(format: "%.1f", film?.rating ?? 7.6), systemImage: "star.fill"); Label("82%", systemImage: "hand.thumbsup.fill") }.font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity))
        case "Episodes", "episodes": return AnyView(VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Episodes")).font(.title3.weight(.bold))
            HStack(alignment: .top, spacing: 12) { ForEach(samples.episodes.prefix(4), id: \.number) { one in
                VStack(alignment: .leading, spacing: 6) {
                    PosterImage(url: one.still).frame(width: 168, height: 95).clipShape(.rect(cornerRadius: 10)); Text(verbatim: "\(one.number). " + ContentText.display(one.name)).font(.caption.weight(.semibold)).lineLimit(1)
                }.frame(width: 168, alignment: .leading)
            } }.fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, inset))
        case "Cast", "cast": return people(L10n.text("Cast"))
        case "Related", "related": return rail(L10n.text("Related"), turned(5))
        case "Stills", "stills": return AnyView(VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Stills")).font(.title2.weight(.bold))
            HStack(spacing: 12) { ForEach(samples.stills.prefix(4), id: \.self) { PosterImage(url: $0).frame(width: 230, height: 130).clipShape(.rect(cornerRadius: 12)) } }.fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, inset))
        default: return nil
        }
    }
    private func songs(_ count: Int, numbered: Bool = false, of rows: [PageData.Row]? = nil) -> some View {
        VStack(spacing: 14) { ForEach(Array((rows ?? samples.rows()).prefix(count).enumerated()), id: \.offset) { index, song in
            HStack(spacing: 12) {
                if numbered { Text("\(index + 1)").font(.subheadline).foregroundStyle(.secondary).frame(width: 22) } else { PosterImage(url: song.poster).frame(width: 46, height: 46).clipShape(.rect(cornerRadius: 8)) }
                VStack(alignment: .leading, spacing: 2) { Text(song.name).font(.body.weight(.medium)); Text(song.artist).font(.caption).foregroundStyle(.secondary) }
                Spacer(); Image(systemName: "heart").foregroundStyle(.secondary)
            }
        } }
    }
    private func records(_ title: String, _ works: some Collection<LayoutSamples.Work>, inset: CGFloat) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.weight(.bold))
            HStack(alignment: .top, spacing: 14) { ForEach(Array(works.prefix(4)), id: \.album) { one in
                VStack(alignment: .leading, spacing: 5) { PosterImage(url: one.cover).frame(width: 148, height: 148).clipShape(.rect(cornerRadius: 12)); Text(one.album).font(.subheadline.weight(.medium)).lineLimit(1); Text(one.author).font(.caption).foregroundStyle(.secondary) }.frame(width: 148, alignment: .leading)
            } }.fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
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
        case "popular": records(L10n.text("Popular Songs on Yingxia"), samples.songs.dropFirst(), inset: gutter)
        case "source": records(L10n.text("Top Charts"), samples.songs.dropFirst(4), inset: gutter)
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
            Text(artist ? first?.author ?? "" : first?.album ?? "").font(.title.weight(.bold))
            Text(artist ? MusicCount.songs(48) : first?.author ?? "").font(.subheadline).foregroundStyle(.secondary)
        }
        let buttons = HStack(spacing: 10) {
            Label(L10n.text("Play"), systemImage: "play.fill").font(.headline).foregroundStyle(Brand.onAccent).padding(.horizontal, 22).frame(height: 44).background(Brand.accent, in: Capsule())
            Label(L10n.text("Shuffle"), systemImage: "shuffle").font(.headline).padding(.horizontal, 18).frame(height: 44).glassSurface(.regular, in: Capsule())
        }
        switch name {
        case "header": return AnyView(VStack(alignment: .leading, spacing: 18) { HStack(spacing: 20) { square(artist ? samples.singer ?? first?.cover : first?.cover, 150, round: artist); words }; buttons }.padding(.bottom, 24))
        case "Artwork": return AnyView(square(artist ? samples.singer ?? first?.cover : first?.cover, size ?? 150, round: artist))
        case "Heading": return AnyView(words.frame(maxWidth: .infinity, alignment: .leading))
        case "Actions": return AnyView(buttons)
        case "songs", "Songs": return AnyView(songs(8, numbered: !artist, of: artist ? samples.artistRows() : samples.albumRows()).padding(.bottom, 24))
        case "related", "Related", "albums", "Albums": return records(L10n.text("Albums"), samples.albums.isEmpty ? Array(samples.songs.dropFirst(2)) : samples.albums, inset: 0)
        default: return nil
        }
    }
    private func book(_ name: String, _ size: CGFloat?) -> AnyView? {
        let one = page == .comic ? samples.comics.first : samples.books.first, section = name.first?.isLowercase == true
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
        case "about", "Overview": return inset(Text(LayoutSamples.about(comic: page == .comic)).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, section ? 20 : 0))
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
            ForEach(0..<4, id: \.self) { row in
                VStack(spacing: 0) {
                    HStack(alignment: .bottom, spacing: 18) { ForEach((page == .comics ? samples.comics : samples.books).dropFirst(row * 3).prefix(3), id: \.name) { PosterImage(url: $0.cover).frame(width: 104, height: 156).clipShape(.rect(cornerRadius: 4)).shadow(color: .black.opacity(0.35), radius: 8, y: 6) } }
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
