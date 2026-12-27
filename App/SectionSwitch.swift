import SwiftUI
import TVCore

/// A page's parts as one native segmented switch in the middle of its bar. Apple TV has no bar, so there it is a row of chips, with the
/// part's own menus after them. A second tab bar cannot stand here: the page already sits in the app's main tab bar, so the
/// segmented picker is the native control for the parts of one page.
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
        Picker("", selection: $chosen) {
            ForEach(items) { item in
                Label(item.title, systemImage: item.symbol).tag(item.value)
                    .accessibilityIdentifier(name + ".section." + item.value.rawValue)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        #endif
    }
}
