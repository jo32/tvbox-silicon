import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

// The spine shelf: books side by side with their spines out. A finger sliding along a shelf (the pointer on a Mac, focus
// on Apple TV) turns the book under it to show its cover while its neighbours lean aside; choosing it takes it off the shelf.

enum MangaSpineLayout {
    static let space = "mangaShelf"
    #if os(tvOS)
    static let height: CGFloat = 320, width: ClosedRange<CGFloat> = 46...66, gap: CGFloat = 2, above: CGFloat = 44
    #elseif os(macOS)
    static let height: CGFloat = 214, width: ClosedRange<CGFloat> = 30...44, gap: CGFloat = 1, above: CGFloat = 26
    #else
    static let height: CGFloat = 196, width: ClosedRange<CGFloat> = 28...39, gap: CGFloat = 1, above: CGFloat = 24
    #endif
    /// Longer comics are thicker books; every book has a height of its own.
    static func size(_ entry: ShelfVolume) -> CGSize {
        let own = MangaBookshelf.build(entry.id, salt: 1), chapters = Double(entry.count?.total ?? 0)
        let thick = min(1, own * 0.6 + min(1, chapters / 250) * 0.6)
        return CGSize(width: (width.lowerBound + (width.upperBound - width.lowerBound) * thick).rounded(),
                      height: (height * (0.86 + 0.14 * MangaBookshelf.build(entry.id, salt: 2))).rounded())
    }
}

/// The book turned out on a shelf, if any. One for the whole page.
@MainActor @Observable final class MangaSpineHand {
    private(set) var out: String?
    @ObservationIgnored private var back: Task<Void, Never>?
    func pull(_ id: String?) {
        back?.cancel()
        guard id != out else { return }
        withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.82)) { out = id }
    }
    /// The finger lifted: the book stays out for a moment, to be tapped, then goes back.
    func rest() {
        back?.cancel()
        back = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.pull(nil) }
        }
    }
}

/// One shelf of spines.
struct MangaSpineRow<Link: View, Items: View>: View {
    let entries: [ShelfVolume]
    let hand: MangaSpineHand
    /// The book flying off the shelf leaves its place empty.
    let taken: String?
    /// A book chosen, with where its cover is, in the shelf page's space.
    let choose: (ShelfVolume, CGRect) -> Void
    /// What opens a book where a spine takes the press itself (Apple TV), and a book's long-press menu.
    @ViewBuilder let link: (ShelfVolume, AnyView) -> Link
    @ViewBuilder let menu: (ShelfVolume) -> Items
    /// Where this shelf is on the page; read only when a book is chosen, so scrolling redraws nothing.
    @State private var place = Place()
    private final class Place { var frame = CGRect.zero }
    #if os(tvOS)
    @FocusState private var focused: String?
    #endif

    var body: some View {
        GeometryReader { proxy in
            let slots = Self.slots(entries, out: hand.out, room: proxy.size.width)
            #if os(tvOS)
            let still = Self.slots(entries, out: nil, room: proxy.size.width)
            #endif
            ZStack(alignment: .topLeading) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    let slot = slots[index]
                    #if os(tvOS)
                    // The remote finds each book where its spine stands, whichever one is turned out: the turned book lay over
                    // the ones before it, and pressing left then found nothing and opened the sidebar.
                    let place = still[index]
                    #else
                    let place = slot
                    #endif
                    book(entry, slot: slot, aside: slot.x - place.x)
                        .frame(width: place.size.width, height: place.size.height, alignment: .bottomLeading)
                        .offset(x: place.x, y: proxy.size.height - place.size.height)
                        .zIndex(slot.out ? 1 : 0)
                        .opacity(entry.id == taken ? 0 : 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            #if os(iOS)
            .overlay {
                MangaSpineTouch(slide: { x in
                    if let index = Self.index(at: x, entries, hand.out, proxy.size.width) { hand.pull(entries[index].id) }
                }, lift: { hand.rest() }, tap: { x in
                    if let index = Self.index(at: x, entries, hand.out, proxy.size.width) { pick(index, room: proxy.size.width, height: proxy.size.height) }
                })
                .accessibilityHidden(true)
            }
            #elseif os(macOS)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    if let index = Self.index(at: point.x, entries, hand.out, proxy.size.width) { hand.pull(entries[index].id) }
                case .ended: hand.pull(nil)
                }
            }
            #endif
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MangaSpineLayout.space)) } action: { place.frame = $0 }
            #if os(tvOS)
            .onChange(of: focused) { _, id in hand.pull(id) }
            #endif
            .accessibilityElement(children: .contain)
        }
        .frame(height: MangaSpineLayout.height)
    }

    @ViewBuilder private func book(_ entry: ShelfVolume, slot: Slot, aside: CGFloat) -> some View {
        let face = MangaSpineBook(entry: entry, own: MangaSpineLayout.size(entry), out: slot.out, squeeze: slot.squeeze).equatable()
        #if os(tvOS)
        let own = MangaSpineLayout.size(entry)
        link(entry, AnyView(Color.clear.frame(width: own.width, height: own.height).overlay(alignment: .bottomLeading) {
            face.frame(width: slot.size.width, height: slot.size.height, alignment: .bottomLeading).offset(x: aside)
        }))
            .buttonStyle(MangaSpineButtonStyle())
            .focused($focused, equals: entry.id)
            .contextMenu { menu(entry) }
        #elseif os(macOS)
        Button { if let index = entries.firstIndex(of: entry) { pick(index) } } label: { face }
            .buttonStyle(.plain)
            .contextMenu { menu(entry) }
        #else
        face.accessibilityAddTraits(.isButton)
            .accessibilityAction { if let index = entries.firstIndex(of: entry) { pick(index) } }
        #endif
    }

    private func pick(_ index: Int, room: CGFloat? = nil, height: CGFloat = MangaSpineLayout.height) {
        let entry = entries[index]
        // Where its cover is, or would be once turned out.
        let own = MangaSpineLayout.size(entry)
        let slots = Self.slots(entries, out: entry.id, room: room ?? place.frame.width)
        choose(entry, CGRect(x: place.frame.minX + slots[index].x, y: place.frame.minY + height - own.height, width: own.height / 1.5, height: own.height))
    }

    // MARK: Where the books stand

    struct Slot: Equatable {
        var x: CGFloat
        var size: CGSize
        var out = false
        /// How narrow a neighbour looks as it leans aside.
        var squeeze: CGFloat = 1
    }

    /// The books from the shelf's leading end; with one turned out, the others lean into what room is left.
    static func slots(_ entries: [ShelfVolume], out: String?, room: CGFloat) -> [Slot] {
        let gap = MangaSpineLayout.gap
        var x: CGFloat = 0
        var slots = entries.map { entry -> Slot in
            let size = MangaSpineLayout.size(entry)
            defer { x += size.width + gap }
            return Slot(x: x, size: size)
        }
        guard let out, let index = entries.firstIndex(where: { $0.id == out }) else { return slots }
        let old = slots[index], wide = (old.size.height / 1.5).rounded(), end = x
        let limit = min(room, max(end + wide - old.size.width, 0))
        // With room left on the shelf no other book is squeezed: the later ones move along. On a full one they all give way
        // alike, so those before a book near the shelf's start are never crushed behind its cover.
        let others = end - old.size.width
        let lean = others > 0 ? min(1, max(0.1, (limit - wide) / others)) : 1
        let start = old.x * lean
        for at in slots.indices where at != index {
            if at < index {
                slots[at].x *= lean; slots[at].squeeze = lean
            } else {
                slots[at].x = start + wide + gap + (slots[at].x - old.x - old.size.width) * lean; slots[at].squeeze = lean
            }
        }
        slots[index] = Slot(x: start, size: CGSize(width: wide, height: old.size.height), out: true)
        return slots
    }

    /// The book under `x` as the shelf stands now.
    static func index(at x: CGFloat, _ entries: [ShelfVolume], _ out: String?, _ room: CGFloat) -> Int? {
        // The turned book gives way at once past where its spine stood, else its wide cover would hide its neighbours
        // from the finger. Checked first: a sliding finger lands there most of the time, and the turned layout
        // then never has to be worked out for the event.
        if out != nil {
            let still = Self.slots(entries, out: nil, room: room)
            if let index = still.firstIndex(where: { x >= $0.x && x < $0.x + $0.size.width + MangaSpineLayout.gap }) { return index }
        }
        let slots = slots(entries, out: out, room: room)
        return slots.firstIndex { x >= $0.x && x < $0.x + $0.size.width * $0.squeeze + MangaSpineLayout.gap }
    }
}

/// A book by its spine, turning to its cover when `out`.
/// Equatable on what it is handed, so turning one book out does not redraw every other shelf's books:
/// the hand is read by every row, and only the row it moves in changes.
private struct MangaSpineBook: View, Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool { a.entry == b.entry && a.own == b.own && a.out == b.out && a.squeeze == b.squeeze }
    let entry: ShelfVolume
    let own: CGSize
    let out: Bool
    let squeeze: CGFloat
    @State private var tint: MangaTint?

    var body: some View {
        let tint = tint ?? MangaTints.kept(entry.cover) ?? DrawnCover.Cloth.of(entry.title).ground
        ZStack(alignment: .bottomLeading) {
            MangaSpineFace(entry: entry, tint: tint.spine, size: own)
                .overlay(Color.black.opacity(out ? 0.45 : (1 - squeeze) * 0.35))
                .scaleEffect(x: out ? 0.16 : squeeze, anchor: .leading)
            if out || !ContinuousMotion.reduced {
                cover.frame(width: own.height / 1.5, height: own.height)
                    .rotation3DEffect(.degrees(out ? 16 : 86), axis: (0, 1, 0), anchor: .leading, perspective: 0.4)
                    .offset(x: out ? own.width * 0.15 : own.width)
                    .opacity(out ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .task(id: entry.cover) {
            guard let found = await MangaTints.tint(entry.cover), !Task.isCancelled, found != self.tint else { return }
            withAnimation(.easeInOut(duration: 0.3)) { self.tint = found }
        }
        .accessibilityElement()
        .accessibilityLabel(entry.title)
        .accessibilityValue([entry.count.map { L10n.text("%lld of %lld chapters", $0.read, $0.total) }, entry.newChapters > 0 ? L10n.text("%d new", entry.newChapters) : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }

    /// Built only while the book is out: a wall of books would otherwise hold a wall of covers.
    @ViewBuilder private var cover: some View {
        if out {
            Color.clear.overlay { ShelfCover(entry: entry) }
                .overlay(alignment: .topLeading) { if entry.newChapters > 0 { MangaRibbon() } }
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .compositingGroup()
                .shadow(color: .black.opacity(0.5), radius: 10, x: 3, y: 4)
                .transition(.identity)
        } else { Color.clear }
    }
}

private struct MangaSpineFace: View {
    let entry: ShelfVolume
    let tint: MangaTint
    let size: CGSize
    var body: some View {
        let light = tint.lightness > 0.6
        let ink = light ? Color.black.opacity(0.82) : Color.white.opacity(0.95)
        let thumb = size.width - 6, letter = (size.width * 0.46).rounded()
        let room = size.height - thumb * 1.3 - 22
        ZStack(alignment: .top) {
            tint.color
            title(ink: ink, letter: letter, room: room).padding(.top, 10)
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottom) {
            Color.clear.frame(width: thumb, height: thumb * 1.3)
                .overlay { ShelfCover(entry: entry, small: true) }
                .clipShape(RoundedRectangle(cornerRadius: 1.5))
                .padding(.bottom, 6)
        }
        .overlay(alignment: .bottom) {
            if entry.newChapters > 0 {
                Text(verbatim: "NEW").font(.system(size: size.width * 0.3, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: size.width * 1.5, height: size.width * 0.42).background(Color.mangaMark)
                    .rotationEffect(.degrees(-18))
                    .offset(y: -thumb * 1.3 - 2)
            }
        }
        // Rounded as a glued spine is.
        .overlay {
            LinearGradient(stops: [.init(color: .black.opacity(0.3), location: 0), .init(color: .white.opacity(0.16), location: 0.2),
                                   .init(color: .clear, location: 0.5), .init(color: .black.opacity(0.3), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
        // The face itself never changes while it leans: rasterised once, the lean is a transform of one texture
        // instead of the title, gradient and thumbnail redrawn every frame.
        .drawingGroup()
    }

    @ViewBuilder private func title(ink: Color, letter: CGFloat, room: CGFloat) -> some View {
        let name = ContentText.display(entry.title)
        if let upright = MangaBookshelf.upright(name, limit: max(1, Int(room / (letter * 1.2)))) {
            Text(upright).font(.system(size: letter, weight: .semibold)).foregroundStyle(ink)
                .multilineTextAlignment(.center).lineSpacing(0).fixedSize()
                .frame(width: size.width, height: room, alignment: .top).clipped()
        } else {
            Text(name).font(.system(size: letter, weight: .semibold)).foregroundStyle(ink).lineLimit(1)
                .frame(width: room, height: size.width, alignment: .leading)
                .rotationEffect(.degrees(90))
                .frame(width: size.width, height: room)
        }
    }
}

#if os(tvOS)
/// The turned book is the focus: no plate or lift of the system's own.
private struct MangaSpineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1, anchor: .bottom)
    }
}
#endif

#if os(iOS)
/// Takes a sideways slide or a tap along a shelf, and leaves an upward one to the page.
private struct MangaSpineTouch: UIViewRepresentable {
    let slide: (CGFloat) -> Void
    let lift: () -> Void
    let tap: (CGFloat) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        // A finger resting on a book turns it out too.
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0.16
        press.delegate = context.coordinator
        view.addGestureRecognizer(press)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)
        context.coordinator.owner = self
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.owner = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var owner: MangaSpineTouch?
        private let feedback = UISelectionFeedbackGenerator()
        @objc func panned(_ gesture: UIPanGestureRecognizer) { follow(gesture) }
        @objc func pressed(_ gesture: UILongPressGestureRecognizer) { follow(gesture) }
        private func follow(_ gesture: UIGestureRecognizer) {
            switch gesture.state {
            case .began, .changed: owner?.slide(gesture.location(in: gesture.view).x)
            case .ended, .cancelled, .failed: owner?.lift()
            default: break
            }
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) { owner?.tap(gesture.location(in: gesture.view).x) }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: pan.view)
            return abs(speed.x) > abs(speed.y)
        }
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            gesture.view === other.view || gesture is UILongPressGestureRecognizer
        }
    }
}
#endif
