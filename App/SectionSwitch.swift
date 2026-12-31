import SwiftUI
import TVCore

/// A page's parts as one switch in the middle of its bar. Apple TV has no bar, so there it is a row of chips, with the
/// part's own menus after them.
struct SectionSwitch<Value: Hashable & RawRepresentable, More: View>: View where Value.RawValue == String {
    struct Item: Identifiable {
        let value: Value
        let title: String, symbol: String
        var id: Value { value }
    }
    let items: [Item]
    @Binding var chosen: Value
    /// For the parts' accessibility identifiers.
    let name: String
    /// What stands after the parts on Apple TV.
    @ViewBuilder let more: () -> More
    #if !os(tvOS)
    @Namespace private var highlight
    #if os(macOS)
    private let height: CGFloat = 34
    #else
    private let height: CGFloat = 44
    #endif
    #endif
    var body: some View {
        #if os(tvOS)
        HStack(spacing: 20) {
            ForEach(items) { item in
                Chip(title: item.title, selected: item.value == chosen, symbol: item.symbol) { chosen = item.value }.fixedSize()
                    .accessibilityIdentifier(name + ".section." + item.value.rawValue)
            }
            Spacer(minLength: 20)
            more()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Layout.gutter)
        .tvFocusSection()
        #else
        // Every part by its icon, the one on show by name too.
        HStack(spacing: 2) {
            ForEach(items) { item in
                let on = item.value == chosen
                Button { withAnimation(ContinuousMotion.highlight) { chosen = item.value } } label: {
                    HStack(spacing: 6) {
                        MenuIcon.toolbarImage(item.symbol)
                        if on { Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize().transition(.opacity) }
                    }
                    .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, on ? 14 : 12).frame(height: height - 8)
                    .background { if on { Capsule().fill(.primary.opacity(0.12)).matchedGeometryEffect(id: "on", in: highlight) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(item.title)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier(name + ".section." + item.value.rawValue)
            }
        }
        .padding(4)
        #if os(iOS)
        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
        #endif
        .fixedSize()
        #endif
    }
}

extension View {
    /// A sideways swipe goes to the page's next or previous part on iPhone and iPad (#10805).
    @ViewBuilder func sectionSwipe<Value: Hashable>(items: [Value], chosen: Binding<Value>, enabled: Bool = true) -> some View {
        #if os(iOS)
        background {
            SectionPan { step in
                guard enabled, let index = items.firstIndex(of: chosen.wrappedValue), items.indices.contains(index + step) else { return nil }
                return { withAnimation(ContinuousMotion.highlight) { chosen.wrappedValue = items[index + step] } }
            }
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
/// A UIKit pan, as the Sources page's (`GroupSwipe`): once it begins, the card under the finger isn't opened. It begins
/// only for a clearly sideways swipe with a part that way, so past the first one iOS 26's swipe back still works, and
/// never on what moves sideways itself: a shelf, the cover flow, a row of spines, a slider.
private struct SectionPan: UIViewRepresentable {
    /// The change a step makes (+1 the next part, -1 the previous); nil when there is none that way.
    let change: (Int) -> (() -> Void)?

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) { anchor.change = change }
    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.detach() }

    final class Anchor: UIView {
        var change: (Int) -> (() -> Void)? = { _ in nil }
        private weak var pan: UIPanGestureRecognizer?
        private lazy var rules = Rules(anchor: self)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            // The pages are beside this view, not in it: the first view holding both takes the pan.
            guard window != nil, var holder = superview else { return }
            while let above = holder.superview, holder.subviews.count < 2 { holder = above }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = rules
            holder.addGestureRecognizer(pan)
            self.pan = pan
        }
        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
        }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        @objc private func swiped(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, let window else { return }
            let moved = pan.translation(in: window), speed = pan.velocity(in: window).x
            guard abs(moved.x) > 2 * abs(moved.y), abs(moved.x) > 80 || (abs(moved.x) > 50 && abs(speed) > 600) else { return }
            change(moved.x < 0 ? 1 : -1)?()
        }
    }

    final class Rules: NSObject, UIGestureRecognizerDelegate {
        private weak var anchor: Anchor?
        init(anchor: Anchor) { self.anchor = anchor }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let anchor, let window = anchor.window, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: window)
            return abs(speed.x) > 2 * abs(speed.y) && anchor.bounds.contains(pan.location(in: anchor))
                && pan.location(in: window).x > 32 && anchor.change(speed.x < 0 ? 1 : -1) != nil
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view, current !== recognizer.view {
                if current is UISlider { return false }
                if let scroll = current as? UIScrollView {
                    if scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                } else if current.gestureRecognizers?.contains(where: { type(of: $0) == UIPanGestureRecognizer.self }) == true {
                    return false
                }
                view = current.superview
            }
            return true
        }
    }
}
#endif
