import SwiftUI
import TVCore

// What the comic bookshelf is made of: its styles, the wood, a book's card and its ribbon.

/// How the bookshelf looks, chosen in its menu.
enum MangaShelfStyle: String, CaseIterable, Identifiable {
    case covers, lightWood, darkWood, spines
    static let key = "manga.shelfStyle"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .covers: L10n.text("Covers")
        case .lightWood: L10n.text("Light Wood")
        case .darkWood: L10n.text("Dark Wood")
        case .spines: L10n.text("Book Spines")
        }
    }
    var symbol: String {
        switch self {
        case .covers: "square.grid.3x3"
        case .lightWood: "rectangle.grid.1x2"
        case .darkWood: "square.stack"
        case .spines: "books.vertical"
        }
    }
    var wood: MangaWood? {
        switch self {
        case .covers: nil
        case .lightWood: .light
        case .darkWood, .spines: .dark
        }
    }
}

extension MangaBookshelf.Category {
    static let key = "manga.shelfCategory"
    var title: String {
        switch self {
        case .all: L10n.text("All")
        case .favorites: L10n.text("Favorites")
        case .reading: L10n.text("Reading")
        case .new: L10n.text("New Chapters")
        case .bookmarks: L10n.text("Bookmarks")
        case .cached: L10n.text("Cached")
        }
    }
    var symbol: String {
        switch self {
        case .all: "books.vertical"
        case .favorites: "heart"
        case .reading: "book"
        case .new: "sparkles"
        case .bookmarks: "bookmark"
        case .cached: "arrow.down.circle"
        }
    }
}

extension MangaLibrary.FavoriteSort {
    static let shelfKey = "manga.shelfSort"
    static let shelfOrder: [Self] = [.recentlyRead, .updates, .added, .title]
    var shelfTitle: String {
        switch self {
        case .updates: L10n.text("New Chapters First")
        case .title: L10n.text("Title")
        case .added: L10n.text("Recently Added")
        case .recentlyRead: L10n.text("Recently Read")
        }
    }
    var shelfSymbol: String {
        switch self {
        case .updates: "sparkles"
        case .title: "textformat"
        case .added: "calendar"
        case .recentlyRead: "clock"
        }
    }
}

// MARK: - Wood

/// The two woods. The boards behind the books are drawn once, in code, and kept as one picture.
enum MangaWood {
    case light, dark
    fileprivate var base: (Double, Double, Double) { self == .light ? (0.80, 0.65, 0.44) : (0.30, 0.19, 0.13) }
    /// Words on the wood.
    var ink: Color { self == .light ? Color(red: 0.24, green: 0.15, blue: 0.07) : Color(red: 0.96, green: 0.91, blue: 0.84) }
    /// The page is the wood, so its controls follow it, not the system's appearance.
    var scheme: ColorScheme { self == .light ? .light : .dark }
    private func shade(_ by: Double) -> Color { Color(red: base.0 * by, green: base.1 * by, blue: base.2 * by) }
    var shelfTop: [Color] { self == .light ? [shade(1.16), shade(1.04)] : [shade(1.5), shade(1.22)] }
    var shelfLip: [Color] { self == .light ? [shade(0.98), shade(0.8)] : [shade(1.02), shade(0.66)] }

    @MainActor private static var boards: [MangaWood: CGImage] = [:]
    @MainActor var board: CGImage? {
        if let kept = Self.boards[self] { return kept }
        let made = Self.draw(self)
        Self.boards[self] = made
        return made
    }

    /// Upright boards with long grain: a slow wave of tone across each board, fine streaks along it.
    private static func draw(_ wood: MangaWood) -> CGImage? {
        let width = 480, height = 720, board = 120
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var seed: UInt64 = wood == .light ? 0x5EED_0001 : 0x5EED_0B0E
        func random() -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 10_000) / 10_000
        }
        let (r, g, b) = wood.base
        func fill(_ by: Double, _ alpha: Double = 1) { context.setFillColor(CGColor(srgbRed: min(1, r * by), green: min(1, g * by), blue: min(1, b * by), alpha: alpha)) }
        for index in 0..<(width / board) {
            let tone = 0.95 + random() * 0.1, phase = random() * 6
            for x in 0..<board {
                let across = Double(x) / Double(board)
                fill(tone + 0.035 * sin(across * 9 + phase) + 0.02 * sin(across * 31 + phase * 2) + (random() - 0.5) * 0.05)
                context.fill(CGRect(x: index * board + x, y: 0, width: 1, height: height))
            }
        }
        // Grain: long thin strokes that lean a little.
        context.setLineCap(.round)
        for _ in 0..<900 {
            let x = random() * Double(width), y = random() * Double(height), long = 40 + random() * 260, lean = (random() - 0.5) * 5
            let by = random() < 0.6 ? 0.72 : 1.22
            context.setStrokeColor(CGColor(srgbRed: min(1, r * by), green: min(1, g * by), blue: min(1, b * by), alpha: 0.05 + random() * 0.12))
            context.setLineWidth(0.4 + random() * 1.1)
            context.move(to: CGPoint(x: x, y: y))
            context.addQuadCurve(to: CGPoint(x: x + lean, y: y + long), control: CGPoint(x: x + lean * 2, y: y + long / 2))
            context.strokePath()
        }
        for index in 0..<(width / board) {
            fill(0.5, 0.7); context.fill(CGRect(x: index * board, y: 0, width: 1, height: height))
            fill(1.3, 0.3); context.fill(CGRect(x: index * board + 1, y: 0, width: 1, height: height))
        }
        return context.makeImage()
    }
}

/// The back of the bookcase, behind the whole page.
struct MangaWoodBackdrop: View {
    let wood: MangaWood
    var body: some View {
        ZStack {
            if let board = wood.board { Image(decorative: board, scale: 2).resizable(resizingMode: .tile) }
            LinearGradient(colors: [.black.opacity(wood == .light ? 0.1 : 0.28), .clear, .black.opacity(wood == .light ? 0.12 : 0.3)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

extension View {
    /// Apple TV has its section switch over the page, not in a bar: the page's backdrop goes on up behind it.
    func underSectionBar() -> some View {
        #if os(tvOS)
        padding(.top, -320)
        #else
        self
        #endif
    }
}

/// One shelf: the board books stand on, its lit top, its front edge, and the shade under it.
struct MangaPlank: View {
    let wood: MangaWood
    #if os(tvOS)
    static let top: CGFloat = 12, lip: CGFloat = 20
    #else
    static let top: CGFloat = 7, lip: CGFloat = 11
    #endif
    static var height: CGFloat { top + lip }
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: wood.shelfTop, startPoint: .top, endPoint: .bottom).frame(height: Self.top)
            LinearGradient(colors: wood.shelfLip, startPoint: .top, endPoint: .bottom).frame(height: Self.lip)
                .overlay(alignment: .top) { Color.white.opacity(wood == .light ? 0.35 : 0.14).frame(height: 0.5) }
        }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [.black.opacity(wood == .light ? 0.26 : 0.45), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.lip * 1.6).offset(y: Self.lip * 1.6)
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

// MARK: - A book's card

extension Color {
    /// The bookshelf's purple: new chapters, and a cover already in the library.
    static let mangaMark = Color(red: 0.49, green: 0.3, blue: 0.93)
}

/// NEW across a cover's corner. The cover clips it.
struct MangaRibbon: View {
    #if os(tvOS)
    private let size: CGFloat = 20, long: CGFloat = 150, out: CGFloat = 32
    #else
    private let size: CGFloat = 10.5, long: CGFloat = 84, out: CGFloat = 17
    #endif
    var body: some View {
        Text(verbatim: "NEW").font(.system(size: size, weight: .heavy)).kerning(0.6).foregroundStyle(.white)
            .padding(.vertical, size * 0.24).frame(width: long).background(Color.mangaMark)
            .rotationEffect(.degrees(-45))
            .frame(width: 0, height: 0).offset(x: out, y: out)
            .accessibilityHidden(true)
    }
}

/// The corner mark of a cover found while browsing that is in the viewer's library already.
struct MangaSavedMark: View {
    #if os(tvOS)
    private let size: CGFloat = 40
    #else
    private let size: CGFloat = 22
    #endif
    var body: some View {
        Image(systemName: "bookmark.fill").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white)
            .frame(width: size, height: size).background(Color.mangaMark, in: Circle())
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .padding(6)
            .accessibilityLabel(L10n.text("In Library"))
    }
}

/// How far a comic is read: a thin bar, and the chapter reached of how many. Empty, but as tall, without a count.
struct MangaShelfProgress: View {
    let entry: ShelfVolume
    var ink: Color = .primary
    #if os(tvOS)
    private let bar: CGFloat = 6, size: CGFloat = 20
    #else
    private let bar: CGFloat = 3, size: CGFloat = 10
    #endif
    var body: some View {
        let count = entry.count
        HStack(spacing: 6) {
            Capsule().fill(ink.opacity(0.18)).frame(height: bar)
                .overlay {
                    GeometryReader { proxy in
                        let part = entry.fraction
                        Capsule().fill(Color.mangaMark).frame(width: part > 0 ? max(bar, proxy.size.width * part) : 0)
                    }
                }
            Text(verbatim: count.map { "\($0.read)/\($0.total)" } ?? " ").font(.system(size: size, weight: .medium)).monospacedDigit()
                .foregroundStyle(ink.opacity(0.65)).lineLimit(1).fixedSize()
        }
        .opacity(count == nil ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel(count.map { L10n.text("%lld of %lld chapters", $0.read, $0.total) } ?? "")
        .accessibilityHidden(count == nil)
    }
}

/// A book on the shelf: its cover (standing on a plank on the wooden shelves), then title, author and progress. `under`
/// is the room between the cover and its words, where the plank runs.
struct MangaShelfBook: View {
    let entry: ShelfVolume
    var ink: Color = .primary
    var under: CGFloat = 8
    var standing = false
    var body: some View {
        #if os(tvOS)
        VStack(spacing: 0) {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { ShelfCover(cover: entry.cover) }
                .coverOverlay(alignment: .topLeading) { if entry.newChapters > 0 { MangaRibbon() } }
            VStack(spacing: 6) {
                TVCoverCaption(title: ContentText.display(entry.title), detail: ContentText.display(entry.detail), quiet: ink.opacity(0.65))
                MangaShelfProgress(entry: entry, ink: ink).padding(.horizontal, 10)
            }
            .padding(.top, under)
        }
        .accessibilityElement(children: .combine)
        #else
        let shape = RoundedRectangle(cornerRadius: standing ? 3 : 10, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay { ShelfCover(cover: entry.cover) }
                .overlay(alignment: .topLeading) { if entry.newChapters > 0 { MangaRibbon() } }
                .overlay {
                    // The crease where a standing book's cover folds.
                    if standing {
                        LinearGradient(stops: [.init(color: .black.opacity(0.22), location: 0), .init(color: .white.opacity(0.16), location: 0.03),
                                               .init(color: .black.opacity(0.12), location: 0.055), .init(color: .clear, location: 0.09)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
                }
                .clipShape(shape)
                .shadow(color: .black.opacity(standing ? 0.4 : 0), radius: standing ? 5 : 0, x: 2, y: 1)
                .zoomCover(cornerRadius: standing ? 3 : 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(ContentText.display(entry.title)).font(.footnote.weight(.semibold)).foregroundStyle(ink)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                Text(ContentText.display(entry.detail)).font(.caption2).foregroundStyle(ink.opacity(0.65)).lineLimit(1)
                MangaShelfProgress(entry: entry, ink: ink).padding(.top, 2)
            }
            .padding(.top, under)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(entry.newChapters > 0 ? L10n.text("%d new", entry.newChapters) : "")
        #endif
    }
}

/// A book's long-press menu, the same on every shelf.
struct MangaShelfMenu: View {
    let entry: MangaBookshelf.Entry
    @State private var store = MangaStore.shared
    @Environment(\.openRoute) private var openRoute
    var body: some View {
        let comic = entry.comic, saved = store.isFavorite(comic)
        Button(entry.progress == nil ? L10n.text("Read") : L10n.text("Continue Reading"), menuIcon: "book") {
            openRoute?(Route { AnyView(MangaDetailView(comic: comic, continuesReading: true)) })
        }
        Button(L10n.text("Details"), menuIcon: "info.circle") { openRoute?(Route { AnyView(MangaDetailView(comic: comic)) }) }
        Button(saved ? L10n.text("Remove from Favorites") : L10n.text("Add to Favorites"), menuIcon: "heart", role: saved ? .destructive : nil) {
            withAnimation(ContinuousMotion.rows) { store.toggleFavorite(comic) }
        }
        if saved, let favorite = store.favorites.first(where: { $0.id == comic.identity }),
           store.visibleSources.contains(where: { $0.key != comic.sourceKey }) {
            Button(L10n.text("Move to Another Source"), menuIcon: "arrow.left.arrow.right") {
                openRoute?(Route { AnyView(MangaMoveFavoriteView(favorite: favorite)) })
            }
        }
        if let progress = entry.progress {
            Button(L10n.text("Remove from History"), menuIcon: "trash", role: .destructive) {
                withAnimation(ContinuousMotion.rows) { store.forget(progress) }
            }
        }
    }
}

/// The spine colours of the books on show, kept while the app runs.
@MainActor enum MangaTints {
    private static let cache: NSCache<NSString, Box> = { let cache = NSCache<NSString, Box>(); cache.countLimit = 1000; return cache }()
    private final class Box { let tint: MangaTint; init(_ tint: MangaTint) { self.tint = tint } }
    static func kept(_ cover: ShelfVolume.Cover) -> MangaTint? {
        if let box = cache.object(forKey: cover.key as NSString) { return box.tint }
        return cover.kept.map { keep($0, cover.key) }
    }
    static func tint(_ cover: ShelfVolume.Cover) async -> MangaTint? {
        if let kept = kept(cover) { return kept }
        guard let image = await cover.image() else { return nil }
        return keep(image, cover.key)
    }
    private static func keep(_ image: CGImage, _ key: String) -> MangaTint {
        let tint = MangaTint(image)
        cache.setObject(Box(tint), forKey: key as NSString)
        return tint
    }
    /// A book whose cover isn't in yet: one of the cloth colours, always the same for one comic.
    static func cloth(_ id: String) -> MangaTint {
        let cloths: [(Double, Double, Double)] = [(0.16, 0.27, 0.46), (0.55, 0.16, 0.18), (0.15, 0.36, 0.3), (0.83, 0.8, 0.72), (0.32, 0.25, 0.45), (0.76, 0.55, 0.2), (0.25, 0.42, 0.56)]
        let cloth = cloths[Int(MangaBookshelf.build(id, salt: 3) * Double(cloths.count - 1))]
        return MangaTint(red: cloth.0, green: cloth.1, blue: cloth.2)
    }
}
