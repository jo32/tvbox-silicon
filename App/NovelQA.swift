#if DEBUG
import SwiftUI
import TVCore

/// Launch flags for screenshots and simulator checks of the Novels section (`-qaSection novels` plus
/// `-qaSubscription <Legado list>` to add a list through the normal subscription path):
/// - `-qaNovelOnly <name,name>` switches on only the sources whose names contain one of these (faster QA searches).
/// - `-qaNovelPage search|sources|shelf` opens that page; `-qaNovelQuery <text>` searches on the search page.
/// - `-qaNovelOpen <source key>|<book url>|<name>` opens a book's page; with `-qaNovelRead 1` it reads on;
///   `-qaNovelChrome 1` keeps the reader bars up; `-qaNovelTheme <NovelTheme>` sets the page colour;
///   `-qaNovelFont <font file>` adds a font as the reader's own and picks it (`none` removes it);
///   `-qaNovelTurns <n>` turns n pages; `-qaNovelPanel text|theme|contents` opens a reader panel;
///   `-qaNovelOrientation left|right|portrait` turns the screen (iOS);
///   `-qaNovelMark 1` bookmarks the page, `-qaNovelSwitch <source name>` reads on from that source's copy, and
///   `-qaNovelPanel bookmarks|sources` opens the bookmarks list or Change Source (#1450, #1452);
///   `-qaNovelJumps 300,20,187` lets go of the chapter slider at those places, 4 s apart; `-qaNovelTOC 1` opens the
///   book's table of contents.
/// - `-qaNovelSection <n>` browses the source's nth heading (from 0); with `-qaNovelList <n>` the nth list under it.
/// - `-qaNovelShelf <n>` puts n books of the source's first explore list on an empty shelf, some read, some with new chapters.
/// - `-qaNovelAutoScroll <delay>` (iOS) scrolls the page up and down for 20 s like a finger and writes the late frames
///   to Library/Caches/qa-scroll.txt.
@MainActor enum NovelQA {
    private static var started = false
    static var tapped = false

    static func start(openRoute: RouteOpener?) async {
        guard !started else { return }
        started = true
        let defaults = UserDefaults.standard
        let store = NovelStore.shared
        if let only = defaults.string(forKey: "qaNovelOnly") {
            let names = only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let all = store.sources.map(\.key)
            let wanted = store.sources.filter { source in names.contains { source.name.contains($0) } }.map(\.key)
            store.setEnabled(false, all)
            store.setEnabled(true, wanted)
        }
        #if os(iOS)
        // `-qaNovelAutoScroll <delay>` scrolls the page as a finger would, frame by frame, and writes the slow frames to
        // Library/Caches/qa-scroll.txt.
        let delay = defaults.double(forKey: "qaNovelAutoScroll")
        if delay > 0 {
            Task { try? await Task.sleep(for: .seconds(delay)); QAScroller.shared.start() }
        }
        #endif
        #if os(iOS)
        // `-qaNovelOrientation left|right|portrait` turns the simulator's screen, to check the reader's margins (#6206).
        if let side = defaults.string(forKey: "qaNovelOrientation"),
           let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene {
            let turn: UIInterfaceOrientationMask = side == "left" ? .landscapeLeft : side == "right" ? .landscapeRight : .portrait
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: turn)) { error in print("QA orientation: \(error)") }
        }
        #endif
        if let theme = defaults.string(forKey: "qaNovelTheme").flatMap(NovelTheme.init(rawValue:)) { store.theme = theme }
        // `-qaNovelFont <path>` adds that font file as the reader's own and picks it (#5081); `none` removes it.
        if let path = defaults.string(forKey: "qaNovelFont") {
            if path == "none" { NovelFonts.shared.removeCustomFont() }
            else if await NovelFonts.shared.importFont(URL(fileURLWithPath: path)) { store.font = .custom }
            print("QA_NOVEL_FONT \(NovelFonts.registeredName ?? "-") font=\(store.font.rawValue)")
        }
        if let count = defaults.string(forKey: "qaNovelShelf").flatMap({ Int($0) }), store.shelf.isEmpty {
            for _ in 0..<40 where store.currentExplore == nil { try? await Task.sleep(for: .milliseconds(500)) }
            if let source = store.currentExplore, let kinds = try? await NovelBooks.shared.exploreKinds(source.key) {
                var books: [NovelBook] = []
                for kind in kinds where !kind.url.isEmpty && books.count < count { books += (try? await NovelBooks.shared.explore(source.key, url: kind.url, page: 1)) ?? [] }
                for (index, book) in books.prefix(count).enumerated().reversed() {
                    let total = 40 + index * 37 % 700
                    if !store.isOnShelf(book) { store.toggleShelf(book, count: total) }
                    if index % 3 != 1 {
                        let at = index * 53 % total
                        store.record(book, chapter: NovelChapter(index: at, title: "\(at + 1)", url: "qa\(at)"), count: total, position: 0.4)
                    }
                }
            }
        }
        // `-qaNovelFakeShelf 1`: made-up books of three sources, for the shelf's filter and Edit.
        if defaults.bool(forKey: "qaNovelFakeShelf"), store.shelf.isEmpty {
            for (index, title) in ["旧巷的银杏", "北境的雪", "月下茶馆", "青石桥", "海上回声", "长夜将尽"].enumerated() {
                store.toggleShelf(NovelBook(sourceKey: ["https://a.example", "https://b.example", "https://c.example"][index % 3], url: "qa\(index)", name: title), count: 100)
            }
        }
        guard let openRoute else { return }
        // The section is still settling in: a page pushed now is lost on iPhone.
        try? await Task.sleep(for: .seconds(1.5))
        switch defaults.string(forKey: "qaNovelPage") {
        case "search": openRoute(Route { AnyView(NovelSearchView()) })
        case "sources": openRoute(Route { AnyView(NovelSourcesView()) })
        case "shelf": openRoute(Route { AnyView(NovelShelfView()) })
        default: break
        }
        if let target = defaults.string(forKey: "qaNovelOpen") {
            let parts = target.split(separator: "|", maxSplits: 2).map(String.init)
            if parts.count >= 2 {
                let book = NovelBook(sourceKey: parts[0], url: parts[1], name: parts.count > 2 ? parts[2] : "")
                openRoute(Route { AnyView(NovelDetailView(book: book)) })
                // `-qaNovelTOC 1` opens its table of contents over it.
                if defaults.bool(forKey: "qaNovelTOC"), let filled = try? await NovelBooks.shared.details(book),
                   let list = try? await NovelBooks.shared.chapters(filled, refresh: false) {
                    openRoute(Route { AnyView(NovelTOCView(book: filled, chapters: list)) })
                }
            }
        }
    }
}

#if os(iOS)
/// Moves the page's biggest scroll view down and back up for a while at a finger's speed, a step every frame, and
/// counts the frames that came late.
@MainActor final class QAScroller: NSObject {
    static let shared = QAScroller()
    private var link: CADisplayLink?
    private weak var view: UIScrollView?
    private var last: CFTimeInterval = 0
    private var started: CFTimeInterval = 0
    private var direction: CGFloat = 1
    private var frames: [Double] = []

    func start() {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height * 1.5, scroll.window != nil { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        // A sheet's list over its page: only what the topmost presented screen shows (All Episodes, #6279).
        for window in windows {
            var top = window.rootViewController
            while let presented = top?.presentedViewController { top = presented }
            if let view = top?.view { walk(view) }
        }
        view = found.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        guard view != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let view else { stop(); return }
        if started == 0 { started = link.timestamp; last = link.timestamp; return }
        frames.append((link.timestamp - last) * 1000)
        last = link.timestamp
        let maxY = max(0, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
        var y = view.contentOffset.y + direction * 1500 * CGFloat(link.duration)
        if y >= maxY { y = maxY; direction = -1 } else if y <= -view.adjustedContentInset.top { y = -view.adjustedContentInset.top; direction = 1 }
        view.contentOffset.y = y
        if link.timestamp - started > 20 { stop() }
    }

    private func stop() {
        link?.invalidate(); link = nil
        let late = frames.filter { $0 > 25 }
        var text = "frames \(frames.count) late>25ms \(late.count) late>50ms \(frames.filter { $0 > 50 }.count) worst \(Int(frames.max() ?? 0))ms\n"
        text += frames.enumerated().filter { $0.element > 25 }.map { "#\($0.offset) \(Int($0.element))ms" }.joined(separator: "\n")
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("qa-scroll.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
#endif
