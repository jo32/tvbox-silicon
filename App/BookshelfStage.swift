import SwiftUI
import TVCore

/// A shelf of books in the style chosen: a wall of covers, books standing on wood, or their spines side by side. Comics and
/// novels share it; each says what a book is, what opens it and what its menu offers.
struct BookshelfStage<Link: View, Items: View, Empty: View, Foot: View>: View {
    let volumes: [ShelfVolume]
    let style: MangaShelfStyle
    /// How tightly the covers pack, where the shelf offers it (the comic bookshelf); the novel
    /// shelf and Apple TV keep the standard room.
    var density: MangaGridDensity = .standard
    /// What the shelf is narrowed to, when it doesn't show everything, and the way back.
    let filter: String?
    let clear: () -> Void
    let read: (ShelfVolume) async -> Void
    let details: (ShelfVolume) -> Void
    /// What opens a book: wrapped around its card, and on Apple TV around its spine.
    @ViewBuilder let link: (ShelfVolume, AnyView) -> Link
    @ViewBuilder let menu: (ShelfVolume) -> Items
    @ViewBuilder let empty: () -> Empty
    @ViewBuilder let foot: () -> Foot
    /// The style on screen: a new one wipes across over it.
    @State private var shown: MangaShelfStyle?
    @State private var changes = 0
    @State private var hand = MangaSpineHand()
    @State private var flight: BookshelfFlight?
    private typealias Room = BookshelfRoom

    var body: some View {
        let entries = volumes, now = shown ?? style
        GeometryReader { proxy in
            ZStack {
                shelf(now, entries, size: proxy.size)
                    .id(now)
                    .zIndex(Double(changes))
                    .transition(MangaWipe.transition)
                #if !os(tvOS)
                if let flight {
                    MangaBookPreview(flight: flight, size: proxy.size, read: { open(flight.entry, reads: true) }, details: { open(flight.entry, reads: false) },
                                     gone: { self.flight = nil }, menu: { menu(flight.entry) })
                    .id(flight.entry.id)
                    .zIndex(Double(changes) + 1)
                    .transition(.opacity)
                }
                #endif
            }
            .coordinateSpace(.named(MangaSpineLayout.space))
        }
        #if os(tvOS)
        .ignoresSafeArea(edges: .horizontal)
        #endif
        .onAppear { shown = style }
        .onChange(of: style) { _, next in change(to: next) }
        #if DEBUG
        // `-qaMangaSpine <n>` turns out the nth book of the spine shelf; `-qaMangaTakes 1` takes it off.
        .task {
            // `-qaMangaWipe <style>` changes to that style after 4 s.
            guard let next = UserDefaults.standard.string(forKey: "qaMangaWipe").flatMap(MangaShelfStyle.init(rawValue:)) else { return }
            try? await Task.sleep(for: .seconds(4))
            change(to: next)
        }
        .task {
            guard let at = (UserDefaults.standard.string(forKey: "qaMangaSpine")).flatMap({ Int($0) }) else { return }
            try? await Task.sleep(for: .seconds(3))
            guard volumes.indices.contains(at) else { return }
            hand.pull(volumes[at].id)
            guard UserDefaults.standard.bool(forKey: "qaMangaTakes") else { return }
            try? await Task.sleep(for: .seconds(2))
            flight = BookshelfFlight(entry: volumes[at], from: CGRect(x: 120, y: 120, width: 120, height: 180))
        }
        #endif
    }

    private func change(to next: MangaShelfStyle) {
        flight = nil
        changes += 1
        withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.2) : .timingCurve(0.4, 0, 0.2, 1, duration: 0.6)) { shown = next }
    }

    private func open(_ entry: ShelfVolume, reads: Bool) {
        Task {
            if reads { await read(entry) } else { details(entry) }
            try? await Task.sleep(for: .seconds(0.6)); flight = nil; hand.pull(nil)
        }
    }

    // MARK: One style

    private func shelf(_ style: MangaShelfStyle, _ entries: [ShelfVolume], size: CGSize) -> some View {
        let room = max(0, min(size.width, Layout.maxWidth) - Room.gutter * 2)
        return ScrollView {
            VStack(spacing: 0) {
                #if !os(tvOS)
                // The category is chosen in a menu, so anything short of all of them is named here, with the way back.
                if let filter {
                    Button { withAnimation(ContinuousMotion.rows) { clear() } } label: {
                        HStack(spacing: 7) {
                            Text(filter).font(.subheadline.weight(.semibold))
                            Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).frame(height: 34)
                        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(filter).accessibilityHint(L10n.text("Show All"))
                    .accessibilityIdentifier("manga.shelf.category")
                    .frame(width: room, alignment: .leading).padding(.bottom, 16)
                }
                #endif
                if entries.isEmpty { empty().padding(.top, 60) }
                else if style == .spines { spines(entries, room: room, height: size.height) }
                else { covers(entries, style, room: room) }
                foot()
                    #if os(tvOS)
                    .padding(.horizontal, Room.edge)
                    #endif
            }
            .padding(.top, style.wood == nil ? 14 : 22).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .environment(\.colorScheme, scheme(style))
        .background { Group { if let wood = style.wood { MangaWoodBackdrop(wood: wood) } else { Backdrop() } }.underSectionBar() }
    }

    @Environment(\.colorScheme) private var system
    private func scheme(_ style: MangaShelfStyle) -> ColorScheme { style.wood?.scheme ?? system }

    /// The narrowest a cover stands at the chosen density, and the room between covers: the
    /// library grid's stops (`MangaLayout.columns`), the standard one this shelf's own.
    private var least: CGFloat {
        #if os(tvOS)
        Room.least
        #elseif os(macOS)
        switch density {
        case .compact: 112
        case .standard: Room.least
        case .large: 180
        }
        #else
        switch density {
        case .compact: 84
        case .standard: Room.least
        case .large: 140
        }
        #endif
    }
    private var spacing: CGFloat {
        #if os(tvOS)
        Room.spacing
        #elseif os(macOS)
        switch density {
        case .compact: 12
        case .standard: Room.spacing
        case .large: 24
        }
        #else
        switch density {
        case .compact: 8
        case .standard: Room.spacing
        case .large: 16
        }
        #endif
    }

    private func covers(_ entries: [ShelfVolume], _ style: MangaShelfStyle, room: CGFloat) -> some View {
        #if os(tvOS)
        let fewest = room < 300 ? 2 : 3
        #else
        // Large covers stand two across a phone, as the library grid's large stop does.
        let fewest = density == .large || room < 300 ? 2 : 3
        #endif
        let count = max(fewest, Int((room + spacing) / (least + spacing)))
        let width = max(1, (room - spacing * CGFloat(count - 1)) / CGFloat(count))
        let rows = stride(from: 0, to: entries.count, by: count).map { Array(entries[$0..<min($0 + count, entries.count)]) }
        let wood = style.wood, under = wood == nil ? 8 : MangaPlank.height + 8
        return LazyVStack(spacing: wood == nil ? 18 : 24) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(row) { entry in
                        link(entry, AnyView(MangaShelfBook(entry: entry, ink: wood?.ink ?? .primary, under: under, standing: wood != nil)))
                        .cardButton()
                        .contextMenu { menu(entry) }
                        .frame(width: width)
                        .accessibilityIdentifier("manga.shelf.book")
                    }
                }
                .frame(width: room, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(alignment: .top) { if let wood { MangaPlank(wood: wood).offset(y: (width * Room.ratio).rounded()) } }
                #if os(tvOS)
                .focusSection()
                #endif
            }
        }
    }

    private func spines(_ entries: [ShelfVolume], room: CGFloat, height: CGFloat) -> some View {
        let shelves = MangaBookshelf.shelves(widths: entries.map { Double(MangaSpineLayout.size($0).width + MangaSpineLayout.gap) }, room: Double(room))
        let whole = MangaSpineLayout.height + MangaSpineLayout.above + MangaPlank.height
        // Empty shelves down to the foot of the screen: a bookcase, not a strip of one.
        let spare = max(0, Int((height / whole).rounded(.up)) - shelves.count)
        return LazyVStack(spacing: 0) {
            ForEach(shelves, id: \.lowerBound) { range in
                VStack(spacing: 0) {
                    MangaSpineRow(entries: Array(entries[range]), hand: hand, taken: flight?.entry.id) { entry, from in
                        hand.pull(entry.id)
                        withAnimation(nil) { flight = BookshelfFlight(entry: entry, from: from) }
                    } link: { link($0, $1) } menu: { menu($0) }
                    .frame(width: room)
                    MangaPlank(wood: .dark)
                }
                .padding(.top, MangaSpineLayout.above)
                #if os(tvOS)
                .focusSection()
                #endif
            }
            ForEach(0..<spare, id: \.self) { _ in
                MangaPlank(wood: .dark).padding(.top, MangaSpineLayout.height + MangaSpineLayout.above)
            }
        }
    }
}

/// A book taken off the shelf, and where its cover was.
struct BookshelfFlight: Equatable {
    let entry: ShelfVolume
    let from: CGRect
}

/// How wide a book stands, and the room around them.
private enum BookshelfRoom {
    #if os(tvOS)
    /// The shelves run to the screen's edges, past the part a television may cut off; the books stay inside it.
    static let edge: CGFloat = 80
    static let least: CGFloat = 220, spacing: CGFloat = 40, gutter = Layout.gutter + edge
    static let ratio: CGFloat = 1.5
    #elseif os(macOS)
    static let least: CGFloat = 140, spacing: CGFloat = 20, gutter = DiscoverLayout.gutter
    static let ratio: CGFloat = 4.0 / 3.0
    #else
    static let least: CGFloat = 104, spacing: CGFloat = 14, gutter = DiscoverLayout.gutter
    static let ratio: CGFloat = 4.0 / 3.0
    #endif
}

/// A new shelf style drawn across over the old one from the trailing edge, as the finger would pull it in.
private enum MangaWipe {
    @MainActor static var transition: AnyTransition {
        ContinuousMotion.reduced ? .opacity
            : .asymmetric(insertion: .modifier(active: Cut(shown: 0), identity: Cut(shown: 1)), removal: .modifier(active: Stay(amount: 0.999), identity: Stay(amount: 1)))
    }
    struct Cut: ViewModifier {
        let shown: CGFloat
        func body(content: Content) -> some View { content.clipShape(Edge(shown: shown)) }
    }
    /// The old style under it, there until the new one covers it.
    struct Stay: ViewModifier {
        let amount: Double
        func body(content: Content) -> some View { content.opacity(amount) }
    }
    struct Edge: Shape {
        var shown: CGFloat
        var animatableData: CGFloat { get { shown } set { shown = newValue } }
        func path(in rect: CGRect) -> Path {
            // Past the page's own frame: the wood runs under the bars.
            let all = rect.insetBy(dx: -400, dy: -400)
            guard shown < 1 else { return Path(all) }
            let edge = rect.maxX - rect.width * shown
            return Path(CGRect(x: edge, y: all.minY, width: all.maxX - edge, height: all.height))
        }
    }
}

#if !os(tvOS)
// MARK: - A book in the hand

/// A book taken off the spine shelf: it flies to the middle over the blurred shelf, turning as a book in space, with its
/// title and how far it is read under it. Read opens it; a tap beside it puts it back.
private struct MangaBookPreview<Items: View>: View {
    let flight: BookshelfFlight
    let size: CGSize
    let read: () -> Void
    let details: () -> Void
    let gone: () -> Void
    @ViewBuilder let menu: () -> Items
    @State private var landed = false
    @State private var cover: CGImage?

    init(flight: BookshelfFlight, size: CGSize, read: @escaping () -> Void, details: @escaping () -> Void, gone: @escaping () -> Void,
         @ViewBuilder menu: @escaping () -> Items) {
        self.flight = flight; self.size = size; self.read = read; self.details = details; self.gone = gone; self.menu = menu
        _cover = State(initialValue: flight.entry.cover.kept)
    }

    var body: some View {
        let entry = flight.entry
        let width = max(90, min(240, size.width * 0.56, (size.height - 256) / 1.5))
        let middle = CGPoint(x: size.width / 2, y: (size.height - width * 1.5 - 236) / 2 + width * 0.75)
        ZStack {
            Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.35)).ignoresSafeArea()
                .opacity(landed ? 1 : 0)
                .contentShape(Rectangle()).onTapGesture(perform: putBack)
                .accessibilityLabel(L10n.text("Close")).accessibilityAddTraits(.isButton)
            MangaBook3D(cover: cover, title: entry.title, width: width, chapters: entry.count?.total ?? 0)
                .scaleEffect(landed ? 1 : flight.from.height / (width * 1.5))
                .position(landed ? middle : CGPoint(x: flight.from.midX, y: flight.from.midY))
                .simultaneousGesture(TapGesture().onEnded { read() })
            VStack(spacing: 6) {
                Text(ContentText.display(entry.title)).font(.title3.weight(.bold)).multilineTextAlignment(.center).lineLimit(2)
                if !entry.detail.isEmpty { Text(ContentText.display(entry.detail)).font(.subheadline).opacity(0.7).lineLimit(1) }
                MangaShelfProgress(entry: entry, ink: .white).frame(width: 190).padding(.top, 8)
                HStack(spacing: 12) {
                    Button(action: read) {
                        Label(entry.started ? L10n.text("Continue") : entry.isAudio ? L10n.text("Listen") : L10n.text("Read"), systemImage: entry.isAudio ? "headphones" : "book.fill")
                            .font(.headline).foregroundStyle(.black).padding(.horizontal, 24).frame(height: 46).background(.white, in: Capsule()).contentShape(Capsule())
                    }
                    .accessibilityIdentifier("manga.preview.read")
                    Button(action: details) {
                        Image(systemName: "info").font(.headline).frame(width: 46, height: 46)
                            .glassSurface(.regular.interactive(), in: Circle()).contentShape(Circle())
                    }
                    .accessibilityLabel(L10n.text("Details"))
                    Menu { menu() } label: {
                        Image(systemName: "ellipsis").font(.headline).frame(width: 46, height: 46)
                            .glassSurface(.regular.interactive(), in: Circle()).contentShape(Circle())
                    }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L10n.text("More"))
                }
                .buttonStyle(.plain).padding(.top, 16)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 32)
            .frame(width: min(size.width, 460), height: 200, alignment: .top)
            .position(x: size.width / 2, y: middle.y + width * 0.75 + 136)
            .opacity(landed ? 1 : 0).offset(y: landed ? 0 : 16)
        }
        .environment(\.colorScheme, .dark)
        .task {
            if cover == nil { cover = await entry.cover.image() }
            withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.55, dampingFraction: 0.84)) { landed = true }
            // The sharp cover once it is large.
            if let sharp = await entry.cover.sharp(width: 800), !Task.isCancelled { cover = sharp }
        }
        #if os(macOS)
        .onExitCommand(perform: putBack)
        #endif
        .accessibilityAction(.escape, putBack)
    }

    private func putBack() {
        withAnimation(ContinuousMotion.settle) { landed = false } completion: { gone() }
    }
}
#endif
