import SwiftUI
import TVCore

/// A shelf of books in the style chosen: a wall of covers, books standing on wood, or their spines side by side. Comics and
/// novels share it; each says what a book is, what opens it and what its menu offers.
struct BookshelfStage<Link: View, Items: View, Empty: View, Foot: View>: View {
    let volumes: [ShelfVolume]
    let style: MangaShelfStyle
    /// What the shelf is narrowed to, when it doesn't show everything, and the way back.
    let filter: String?
    let clear: () -> Void
    /// Pulling the shelf down asks every book's source for new chapters (#10561, #10562); nil leaves the pull as it was.
    var refresh: (() async -> Void)? = nil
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
    /// Cover Flow's book in the middle.
    @State private var flowCurrent: String?
    /// A preview's Read or Details is already opening its page: a second tap must not push it again (#11539).
    @State private var opening = false
    #if os(tvOS)
    @FocusState private var flowFocus: String?
    #endif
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
        #if !os(tvOS)
        // The book in the hand follows the shelf: removed in its own menu it leaves too, else it stood there with nothing behind its buttons.
        .onChange(of: volumes) { _, now in
            guard let held = flight else { return }
            if let entry = now.first(where: { $0.id == held.entry.id }) { if entry != held.entry { flight = BookshelfFlight(entry: entry, from: held.from) } }
            else { withAnimation(ContinuousMotion.settle) { flight = nil }; hand.pull(nil) }
        }
        #endif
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
        // The preview comes down before its page is pushed: taking it (and its swipe-back holder) out of the stack
        // part-way through the push could leave the shelf frozen (#11539).
        guard !opening else { return }
        opening = true
        Task {
            withAnimation(.easeOut(duration: 0.15)) { flight = nil }
            hand.pull(nil)
            try? await Task.sleep(for: .seconds(0.16))
            if reads { await read(entry) } else { details(entry) }
            opening = false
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
                else if style == .coverFlow { flow(entries, room: room) }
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
        #if os(iOS)
        .modifier(BookshelfRefresh(refresh: refresh))
        #endif
        .environment(\.colorScheme, scheme(style))
        .background { Group { if let wood = style.wood { MangaWoodBackdrop(wood: wood) } else { Backdrop() } }.underSectionBar() }
    }

    @Environment(\.colorScheme) private var system
    private func scheme(_ style: MangaShelfStyle) -> ColorScheme { style.wood?.scheme ?? system }

    private func covers(_ entries: [ShelfVolume], _ style: MangaShelfStyle, room: CGFloat) -> some View {
        let count = max(room < 300 ? 2 : 3, Int((room + Room.spacing) / (Room.least + Room.spacing)))
        let width = max(1, (room - Room.spacing * CGFloat(count - 1)) / CGFloat(count))
        let rows = stride(from: 0, to: entries.count, by: count).map { Array(entries[$0..<min($0 + count, entries.count)]) }
        let wood = style.wood, under = wood == nil ? 8 : MangaPlank.height + 8
        return LazyVStack(spacing: wood == nil ? 18 : 24) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(alignment: .top, spacing: Room.spacing) {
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

    /// The 3D cover flow from the browse page, on the viewer's own shelf. A tap on the middle book opens it; a tap on a
    /// neighbour brings that book to the middle, and a long press offers the shelf's menu.
    private func flow(_ entries: [ShelfVolume], room: CGFloat) -> some View {
        #if os(tvOS)
        let own: CGFloat = 280
        #else
        let own = max(150, min(230, (room * 0.5).rounded()))
        #endif
        let high = (own * 1.5).rounded()
        let shown = entries.first { $0.id == flowCurrent } ?? entries.first
        let index = entries.firstIndex { $0.id == shown?.id } ?? 0
        return VStack(spacing: 14) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { at, entry in
                        flowCard(entry, at: at, index: index, width: own, high: high)
                            .frame(width: own, height: high)
                            .zIndex(-Double(abs(at - index)))
                            .id(entry.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(0, (room - own) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $flowCurrent, anchor: .center)
            .scrollIndicators(.never)
            .scrollClipDisabled()
            .frame(width: room, height: high)
            #if os(macOS)
            .overlay { flowArrows(entries, index: index) }
            #endif
            if let shown {
                flowWords(shown, room: room)
            }
            flowDots(entries.count, index: index)
        }
        .animation(ContinuousMotion.settle, value: shown?.id)
        #if os(tvOS)
        .padding(.top, 34)
        .onChange(of: flowFocus) { _, id in if let id { withAnimation(ContinuousMotion.settle) { flowCurrent = id } } }
        .focusSection()
        #endif
        .onAppear {
            if flowCurrent == nil || !entries.contains(where: { $0.id == flowCurrent }) { flowCurrent = entries.first?.id }
        }
        .onChange(of: entries.map(\.id)) { old, ids in
            if flowCurrent == old.first { flowCurrent = ids.first }
            else if flowCurrent.map({ !ids.contains($0) }) ?? true { flowCurrent = ids.first }
        }
    }

    /// What stands under Cover Flow's middle cover. A novel says how far it is read, the chapter it stopped in and what
    /// it is about, then offers the way back in (#10782); a comic keeps its chapter progress.
    @ViewBuilder private func flowWords(_ entry: ShelfVolume, room: CGFloat) -> some View {
        if case .book = entry.cover {
            VStack(spacing: 5) {
                Text(ContentText.display(entry.title)).font(.title3.weight(.bold))
                    .multilineTextAlignment(.center).lineLimit(2)
                if !entry.detail.isEmpty {
                    Text(ContentText.display(entry.detail)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(L10n.text("Read %lld%%", entry.percent)).font(.caption.weight(.medium))
                    .foregroundStyle(.secondary).monospacedDigit()
                if !entry.chapter.isEmpty {
                    Text(ContentText.display(entry.chapter)).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                if !entry.blurb.isEmpty {
                    Text(ContentText.display(entry.blurb)).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 4).padding(.top, 2)
                }
                #if !os(tvOS)
                Button { Task { await read(entry) } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: entry.isAudio ? "headphones" : "book.fill")
                            .font(.system(size: 17, weight: .semibold)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(flowReadTitle(entry)).font(.headline)
                            Text(ContentText.display(entry.title)).font(.caption.weight(.medium)).opacity(0.7).lineLimit(1)
                        }
                        .lineLimit(1).multilineTextAlignment(.leading)
                    }
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 20).frame(maxWidth: .infinity).frame(height: 54)
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.08), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("manga.shelf.continue")
                .frame(maxWidth: min(420, room * 0.84))
                .padding(.top, 10)
                #endif
            }
            .frame(maxWidth: min(520, room))
            .id(entry.id).transition(.opacity)
        } else {
            VStack(spacing: 6) {
                Text(ContentText.display(entry.title)).font(.title3.weight(.bold))
                    .multilineTextAlignment(.center).lineLimit(2)
                if !entry.detail.isEmpty {
                    Text(ContentText.display(entry.detail)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if entry.count != nil {
                    MangaShelfProgress(entry: entry).frame(width: min(190, room * 0.6)).padding(.top, 4)
                }
            }
            .frame(maxWidth: min(520, room))
            .id(entry.id).transition(.opacity)
        }
    }

    #if !os(tvOS)
    private func flowReadTitle(_ entry: ShelfVolume) -> String {
        if entry.isAudio { return entry.started ? L10n.text("Continue Listening") : L10n.text("Listen") }
        return entry.started ? L10n.text("Continue Reading") : L10n.text("Read")
    }
    #endif

    @ViewBuilder private func flowCard(_ entry: ShelfVolume, at: Int, index: Int, width: CGFloat, high: CGFloat) -> some View {
        #if os(tvOS)
        // The remote brings a book to the middle by focusing it, as on a source's featured books.
        link(entry, AnyView(Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay { ShelfCover(entry: entry) }
            .coverOverlay(alignment: .topLeading) { if entry.newChapters > 0 { MangaRibbon() } }))
            .cardButton()
            .contextMenu { menu(entry) }
            .focused($flowFocus, equals: entry.id)
            .scaleEffect(at == index ? 1 : 0.84)
            .animation(ContinuousMotion.settle, value: index)
            .accessibilityLabel(entry.title)
        #else
        let face = Color.clear
            .overlay { ShelfCover(entry: entry) }
            .overlay(alignment: .topLeading) { if entry.newChapters > 0 { MangaRibbon() } }
            .frame(width: width, height: high)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
            .zoomCover(cornerRadius: 12)
            .contentShape(Rectangle())
        let reduced = ContinuousMotion.reduced
        Group {
            if at == index { link(entry, AnyView(face)).accessibilityLabel(entry.title) }
            else {
                Button { withAnimation(ContinuousMotion.settle) { flowCurrent = entry.id } } label: { face }
                    .accessibilityLabel(entry.title)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { menu(entry) }
        .visualEffect { content, proxy in
            let away = (proxy.frame(in: .scrollView(axis: .horizontal)).midX - width / 2) / width
            return coverFlowEffect(content, away: away, width: width, reduced: reduced)
        }
        .accessibilityIdentifier("manga.shelf.book")
        #endif
    }

    private func flowDots(_ count: Int, index: Int) -> some View {
        Group {
            if count <= 12 {
                HStack(spacing: 7) {
                    ForEach(0..<count, id: \.self) { at in
                        Capsule().fill(.primary.opacity(at == index ? 0.75 : 0.2))
                            .frame(width: at == index ? 16 : 6, height: 6)
                    }
                }
            } else {
                Text(verbatim: "\(index + 1) / \(count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .animation(ContinuousMotion.highlight, value: index)
        .accessibilityHidden(true)
    }

    #if os(macOS)
    private func flowArrows(_ entries: [ShelfVolume], index: Int) -> some View {
        HStack {
            flowArrow("chevron.left", L10n.text("Previous"), at: index - 1, entries: entries)
            Spacer()
            flowArrow("chevron.right", L10n.text("Next"), at: index + 1, entries: entries)
        }
        .padding(.horizontal, 10)
    }
    private func flowArrow(_ symbol: String, _ name: String, at: Int, entries: [ShelfVolume]) -> some View {
        Button { if entries.indices.contains(at) { withAnimation(ContinuousMotion.settle) { flowCurrent = entries[at].id } } } label: {
            Image(systemName: symbol).font(.headline).frame(width: 34, height: 34)
                .glassSurface(.regular.interactive(), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(name)
        .opacity(entries.indices.contains(at) ? 1 : 0).disabled(!entries.indices.contains(at))
    }
    #endif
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
            if cover == nil { cover = await entry.cover.image() ?? entry.drawn }
            withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.55, dampingFraction: 0.84)) { landed = true }
            // The sharp cover once it is large.
            if let sharp = await entry.cover.sharp(width: 800), !Task.isCancelled { cover = sharp }
        }
        #if os(macOS)
        .onExitCommand(perform: putBack)
        #endif
        .accessibilityAction(.escape, putBack)
        #if os(iOS)
        // The preview is an overlay on the shelf, not a pushed page: Back (and the edge swipe) must put
        // the book back on the shelf, not leave the shelf altogether (#11078).
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: putBack) {
                    Image(systemName: "chevron.left").font(.headline)
                }
                .accessibilityLabel(L10n.text("Back"))
                .accessibilityIdentifier("manga.preview.back")
            }
        }
        .background(PreviewSwipeBack(putBack: putBack))
        #endif
    }

    private func putBack() {
        withAnimation(ContinuousMotion.settle) { landed = false } completion: { gone() }
    }
}

#if os(iOS)
/// While a book preview is up, swiping back puts the book back on the shelf, the same one step back as on
/// any pushed page: the preview is an overlay, so the navigation controller's own pop would leave the shelf
/// altogether. Its pop gestures are held off and a swipe from the left edge
/// calls `putBack` instead (#11078); anywhere else a finger turns the book.
private struct PreviewSwipeBack: UIViewControllerRepresentable {
    var putBack: @MainActor () -> Void
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.putBack = putBack }
    static func dismantleUIViewController(_ controller: Controller, coordinator: Coordinator) { controller.handBack() }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var putBack: @MainActor () -> Void = {}
        private var swipes: [UIPanGestureRecognizer] = []
        private var put = false
        /// Kept: by the time the view is taken apart, `navigationController` is gone and its swipes would stay off.
        private weak var stack: UINavigationController?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard let stack = navigationController else { return }
            self.stack = stack
            stack.interactivePopGestureRecognizer?.isEnabled = false
            if #available(iOS 26.0, *) { stack.interactiveContentPopGestureRecognizer?.isEnabled = false }
            guard swipes.isEmpty else { return }
            let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(swiped(_:)))
            edge.edges = .left; edge.delegate = self
            stack.view.addGestureRecognizer(edge); swipes.append(edge)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            handBack()
        }

        /// The next page gets the system's own swipes back.
        func handBack() {
            for swipe in swipes { swipe.view?.removeGestureRecognizer(swipe) }
            swipes = []
            stack?.interactivePopGestureRecognizer?.isEnabled = true
            if #available(iOS 26.0, *) { stack?.interactiveContentPopGestureRecognizer?.isEnabled = true }
            stack = nil
        }

        @objc private func swiped(_ swipe: UIPanGestureRecognizer) {
            guard swipe.state == .ended, !put, let view = swipe.view else { return }
            let distance = swipe.translation(in: view).x, speed = swipe.velocity(in: view).x
            guard distance > 80 || (distance > 20 && speed > 400) else { return }
            put = true
            putBack()
        }

        /// The edge's swipe comes first, as the system's does.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gestureRecognizer is UIScreenEdgePanGestureRecognizer && other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }
    }
}
#endif
#endif

#if os(iOS)
/// Pull to refresh on a bookshelf, only where the shelf gave something to refresh (#10561, #10562).
private struct BookshelfRefresh: ViewModifier {
    let refresh: (() async -> Void)?
    func body(content: Content) -> some View {
        if let refresh {
            content.refreshable { await refresh() }
        } else {
            content
        }
    }
}
#endif
