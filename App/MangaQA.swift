#if DEBUG
import SwiftUI
import TVCore

/// Launch flags for screenshots and simulator checks of the Manga section (`-qaSection manga` plus):
/// - `-qaMangaRepo 1` adds Venera's source list (`-qaMangaRepo <url>` another list, `-qaMangaRepoInstall <name,name>`
///   installs its entries, by name or key); `-qaMangaInstall <url,url>` installs those sources first.
/// - `-qaMangaSource <key>` picks the source the page browses; `-qaMangaMode vertical|leftToRight|rightToLeft` the reader.
/// - `-qaMangaPage sources|repo|search|results|categories` opens that page (`-qaMangaQuery <text>` searches; results and
///   categories: one source's, `-qaMangaSource` or the current one).
/// - `-qaMangaOpen <source>@<comic id>` opens a comic; with `-qaMangaRead 1 [-qaMangaChapter <n>] [-qaMangaStartPage <n>]` it reads; `-qaMangaChrome 1` keeps the reader bars up.
/// - `-qaMangaFakeChapters <n>` gives the comic `-qaMangaOpen` opens n made-up chapters with titles and upload days, for
///   the chapter list's scrolling (`<n>n`: titles that are only numbers, the tile grid).
/// - `-qaMangaDetailScroll <0-1>`: the comic page opens scrolled that far down (1: its end), for its chapters.
/// - `-qaMangaScrollTop 1` scrolls the vertical reader up to its Previous Chapter button after it opens.
/// - `-qaMangaHTTPLog 1` (or MANGA_HTTP_LOG=1 for TVBoxProbe) logs each source request's status as `[mangahttp]`.
/// - `-qaMangaLocal <folder>` reads the folder's pictures, by name, as one chapter (`-qaMangaStartPage <n>` to start
///   further in): spreads and white margins to check splitting and trimming on, without a site. Simulators read the
///   Mac's folders as they are. `-qaMangaLandscape 1` turns an iPhone or iPad simulator to landscape first;
///   `-qaMangaTwoPages 0|1`, `-qaMangaFirstPageAlone 0|1` set the two-page switches;
///   `-qaMangaLocalChapters <n>` makes them n chapters;
///   `-qaMangaReadUpTo <n>` and `-qaMangaBookmarks <n,n>` do what a chapter's long-press menu does, on its comic's page.
///   `-qaMangaTurn <n>` turns n screens on in the paged reader, `-qaMangaTurn back<n>` back.
///   `-qaMangaFailChapter <n>`: chapter n (from 0) fails to open after 3 s, as a chapter a site refuses (#1726).
///   `-qaMangaTranslate <seconds>` turns Translate Page on, then goes a page on every <seconds> (0 stays).
/// - Cached chapters (#3700): `-qaMangaDownload all|unread|<n,n>` caches chapters of the comic `-qaMangaOpen` opens,
///   `-qaMangaSelect <n,n>` chooses chapters on its page; `-qaMangaDownloads 1` opens Cached Comics, `comic` the first
///   cached comic's chapters. `-qaMangaOffline 1` makes every comic site and page request fail, as in airplane mode.
@MainActor enum MangaQA {
    private static var started = false
    static let localSource = "qa-local"
    static func fakeChapters(_ details: MangaDetails) -> MangaDetails {
        guard var spec = UserDefaults.standard.string(forKey: "qaMangaFakeChapters") else { return details }
        let numbers = spec.hasSuffix("n")
        if numbers { spec.removeLast() }
        guard let count = Int(spec), count > 0 else { return details }
        var details = details
        let chapters = (1...count).map { MangaChapter(id: "qa-\($0)", title: numbers ? "\($0)" : "Chapter \($0): A Title Long Enough to Need Room") }
        details.groups = [MangaChapterGroup(title: "", chapters: chapters)]
        details.chapterDates = numbers ? [:] : Dictionary(uniqueKeysWithValues: chapters.enumerated().map {
            ($0.element.id, Date(timeIntervalSinceNow: -Double(count - $0.offset) * 86_400 * 3))
        })
        return details
    }
    static var detailAnchor: UnitPoint? {
        UserDefaults.standard.string(forKey: "qaMangaDetailScroll").flatMap(Double.init).map { UnitPoint(x: 0.5, y: $0) }
    }
    nonisolated static var failingChapter: Int? {
        UserDefaults.standard.object(forKey: "qaMangaFailChapter") == nil ? nil : UserDefaults.standard.integer(forKey: "qaMangaFailChapter")
    }

    /// `-qaMangaSlow <seconds>`: the local pages, and each chapter's list of them, take that long to come, as a site's do.
    nonisolated static func waitAsASite() async throws {
        let wait = UserDefaults.standard.double(forKey: "qaMangaSlow")
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
    }

    static func localPages() -> [String] {
        guard let folder = UserDefaults.standard.string(forKey: "qaMangaLocal"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        return names.filter { ["jpg", "jpeg", "png", "webp", "heic"].contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted().map { (folder as NSString).appendingPathComponent($0) }
    }

    static func start(openRoute: RouteOpener?) async {
        guard !started else { return }
        started = true
        let defaults = UserDefaults.standard
        let store = MangaStore.shared
        // `-qaMangaRepo <url>` adds that list instead (a Tachiyomi/Mihon index.pb too); `-qaMangaRepoInstall <name,name>`
        // installs those of its entries, the way a repository page's Install button does.
        let repository = defaults.string(forKey: "qaMangaRepo").flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
        if let repository { store.addRepository(repository) } else if defaults.bool(forKey: "qaMangaRepo") { store.addRepository(MangaSources.veneraRepository) }
        if let names = defaults.string(forKey: "qaMangaRepoInstall")?.split(separator: ",").map(String.init) {
            do {
                let entries = try await MangaSources.shared.entries(of: repository ?? MangaSources.veneraRepository)
                for entry in entries where names.contains(entry.name) || names.contains(entry.key ?? "") { try await store.install(entry) }
            } catch { print("QA manga repository install: \(error)") }
        }
        if let list = defaults.string(forKey: "qaMangaInstall") {
            for address in list.split(separator: ",").compactMap({ URL(string: String($0).trimmingCharacters(in: .whitespaces)) }) {
                let name = address.deletingPathExtension().lastPathComponent
                guard !store.sources.contains(where: { $0.origin == address || $0.key == name }) else { continue }
                do { try await store.install(address) } catch { print("QA manga install \(address): \(error)") }
            }
        }
        if let key = defaults.string(forKey: "qaMangaSource") { store.selectedSource = key }
        if let mode = defaults.string(forKey: "qaMangaMode").flatMap(MangaReaderMode.init(rawValue:)) { store.readerMode = mode }
        // `-qaMangaHistory 1`: made-up comics of three sources in the history, read today to two months ago, for its filter.
        if defaults.bool(forKey: "qaMangaHistory"), store.history.isEmpty {
            let titles = ["海边的灯塔", "星期日侦探", "猫与钢琴", "夜行列车", "山谷来信", "纸飞机", "冬日厨房", "云端书店", "蓝色自行车"]
            for (index, title) in titles.enumerated().reversed() {
                let comic = MangaComic(id: "qa\(index)", sourceKey: ["晴天漫画", "星光漫画", "海风漫画"][index % 3], title: title, subtitle: "", cover: "", tags: [], description: "")
                store.record(.init(comic: comic, chapterID: "1", chapterTitle: "", chapterIndex: 3, chapterCount: 20, page: 2, pageCount: 20,
                                   updated: Date(timeIntervalSinceNow: -Double(index * index) * 86_400)))
            }
        }
        // `-qaMangaShelf <n>`: n comics of the current source's first page go on the shelf, some read, some with new chapters.
        if let count = defaults.string(forKey: "qaMangaShelf").flatMap({ Int($0) }), store.favorites.isEmpty, let source = store.currentSource {
            var comics: [MangaComic] = [], cursor: MangaCursor?
            repeat {
                guard let result = try? await MangaRuntime.shared.explore(source.key, page: 0, cursor: cursor) else { break }
                comics += result.shelves.flatMap(\.comics) + result.page.comics
                cursor = result.page.next
            } while comics.count < count && cursor != nil
            for (index, comic) in comics.prefix(count).enumerated().reversed() {
                store.toggleFavorite(comic)
                let total = 8 + index * 7 % 60
                if index % 3 != 1 {
                    store.record(.init(comic: comic, chapterID: "\(index)", chapterTitle: "", chapterIndex: index * 5 % total, chapterCount: total, page: 3, pageCount: 20))
                }
                store.qaNewChapters(index % 4 == 0 ? 2 : 0, total: total, of: comic)
            }
        }
        // `-qaMangaTwoPages 0|1` and `-qaMangaFirstPageAlone 0|1`: the reader's two-page switches (#3844).
        if defaults.object(forKey: "qaMangaTwoPages") != nil { store.pagesSideBySide = defaults.bool(forKey: "qaMangaTwoPages") }
        if defaults.object(forKey: "qaMangaFirstPageAlone") != nil { store.coverAlone = defaults.bool(forKey: "qaMangaFirstPageAlone") }
        #if os(iOS)
        // `-qaMangaLandscape 1` turns the simulator's screen, for the two-page layout: a comic opened with -qaMangaOpen too.
        if defaults.bool(forKey: "qaMangaLandscape"),
           let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { error in print("QA landscape: \(error)") }
        }
        #endif
        guard let openRoute else { return }
        // With its source kept from an earlier launch this gets here before the section itself has finished opening.
        try? await Task.sleep(for: .seconds(1.5))
        switch defaults.string(forKey: "qaMangaPage") {
        case "sources": openRoute(Route { AnyView(MangaSourcesView()) })
        case "repo": openRoute(Route { AnyView(MangaRepositoryView(url: repository ?? MangaSources.veneraRepository)) })
        case "search": openRoute(Route { AnyView(MangaSearchView()) })
        case "results":
            let source = defaults.string(forKey: "qaMangaSource") ?? store.currentSource?.key ?? "", keyword = defaults.string(forKey: "qaMangaQuery") ?? ""
            openRoute(Route { AnyView(MangaSourceResults(source: source, keyword: keyword)) })
        case "categories":
            let source = defaults.string(forKey: "qaMangaSource") ?? store.currentSource?.key ?? ""
            openRoute(Route { AnyView(MangaCategoriesView(source: source)) })
        default: break
        }
        if let target = defaults.string(forKey: "qaMangaOpen"), let at = target.firstIndex(of: "@") {
            let comic = MangaComic(id: String(target[target.index(after: at)...]), sourceKey: String(target[..<at]), title: "")
            openRoute(Route { AnyView(MangaDetailView(comic: comic)) })
        }
        if defaults.string(forKey: "qaMangaLocal") != nil { openRoute(Route { AnyView(MangaQALocalReader()) }) }
        #if !os(tvOS)
        switch defaults.string(forKey: "qaMangaDownloads") {
        case "1": openRoute(Route { AnyView(ComicDownloadsView()) })
        case "comic":
            if let first = ComicDownloadLibrary.shared.comics.first?.id { openRoute(Route { AnyView(ComicDownloadedComicView(id: first)) }) }
        default: break
        }
        #endif
    }

    /// `-qaMangaTranslate <seconds>`: turns page translation on once the reader's pages are in, then goes a page on every
    /// <seconds> (0 stays), noting each turn in the diagnostics log ("qa", "manga translate page N") to time translation by.
    static func translate(_ model: MangaReaderModel) async {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "qaMangaTranslate") != nil else { return }
        let every = defaults.double(forKey: "qaMangaTranslate")
        while model.currentPages.isEmpty {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, model.currentPages.indices.contains(model.position.page) else { return }
        model.translation.toggle(url: model.currentPages[model.position.page])
        Diagnostics.shared.record(.info, "qa", "manga translate on page=\(model.position.page + 1)")
        guard every > 0 else { return }
        var page = model.position.page
        while page + 1 < model.currentPages.count {
            do { try await Task.sleep(for: .seconds(every)) } catch { return }
            page += 1
            model.target = .init(chapter: model.position.chapter, page: page)
            Diagnostics.shared.record(.info, "qa", "manga translate page \(page + 1)")
        }
    }
}

#if os(iOS)
/// `-qaMangaSideways 1`: the reader laid out at the screen's landscape size and turned a quarter, for the two-page layout
/// on an iPad simulator, which neither the command line nor `requestGeometryUpdate` turns. Turn the screenshot back
/// (`sips -r 90`) to look at it.
struct MangaQASideways: ViewModifier {
    func body(content: Content) -> some View {
        if UserDefaults.standard.bool(forKey: "qaMangaSideways") {
            GeometryReader { proxy in
                content.frame(width: proxy.size.height, height: proxy.size.width)
                    .rotationEffect(.degrees(-90))
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .ignoresSafeArea()
        } else {
            content
        }
    }
}
#endif

/// Opens the reader on `-qaMangaLocal`'s pictures the way a comic's page does: full screen, or in the window on the Mac.
private struct MangaQALocalReader: View {
    @State private var reading: MangaReading?
    /// `-qaMangaLocalChapters <n>`: the pictures as n chapters, for the reader's chapter list (#3917).
    private let local = MangaReading(comic: MangaComic(id: "qa", sourceKey: MangaQA.localSource, title: "QA Pages"),
                                     chapters: (0..<UserDefaults.standard.integer(forKey: "qaMangaLocalChapters")).map { MangaChapter(id: "qa-\($0 + 1)", title: "Chapter \($0 + 1)") },
                                     chapter: 0, page: UserDefaults.standard.integer(forKey: "qaMangaStartPage"))
    var body: some View {
        #if os(macOS)
        MangaReaderView(reading: local)
        #else
        Color.black.ignoresSafeArea()
            .fullScreenCover(item: $reading) { MangaReaderView(reading: $0) }
            // Presented once the push has settled: a cover asked for while the page slides in doesn't show.
            .task {
                try? await Task.sleep(for: .seconds(1))
                if reading == nil { reading = local }
            }
        #endif
    }
}
#endif
