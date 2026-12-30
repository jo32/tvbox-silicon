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

/// Horizontal swipe between top-bar sections on iPhone and iPad (#10805).
struct SectionSwipe<Value: Hashable>: ViewModifier {
    let items: [Value]
    @Binding var chosen: Value
    var enabled = true

    func body(content: Content) -> some View {
        #if os(iOS)
        content.simultaneousGesture(
            DragGesture(minimumDistance: 28).onEnded { value in
                guard enabled,
                      let target = Self.next(from: chosen, in: items, width: value.translation.width, height: value.translation.height)
                else { return }
                withAnimation(ContinuousMotion.highlight) { chosen = target }
            },
            including: enabled && items.count > 1 ? .all : .subviews
        )
        #else
        content
        #endif
    }

    static func next(from current: Value, in items: [Value], width: CGFloat, height: CGFloat) -> Value? {
        guard items.count > 1,
              abs(width) >= 60,
              abs(width) > abs(height) * 1.5,
              let index = items.firstIndex(of: current) else { return nil }
        let step = width < 0 ? 1 : -1
        let nextIndex = index + step
        guard items.indices.contains(nextIndex) else { return nil }
        return items[nextIndex]
    }
}

extension View {
    /// Lets iPhone and iPad viewers swipe horizontally between top-bar sections (#10805).
    func sectionSwipe<Value: Hashable>(items: [Value], chosen: Binding<Value>, enabled: Bool = true) -> some View {
        modifier(SectionSwipe(items: items, chosen: chosen, enabled: enabled))
    }
}
