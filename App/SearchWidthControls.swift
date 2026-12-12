import SwiftUI
import TVCore

/// How many sources of each runtime a search asks at once (`SearchWidths`), each set on its own. On iPhone, iPad and
/// the Mac it is a submenu of the search page's View Options; on the TV, rows in Sources to Search.
private struct SearchWidthValues: DynamicProperty {
    @AppStorage(SearchWidths.key(.python)) var python = SearchWidths.defaultWidth(.python)
    @AppStorage(SearchWidths.key(.javascript)) var javascript = SearchWidths.defaultWidth(.javascript)
    @AppStorage(SearchWidths.key(.node)) var node = SearchWidths.defaultWidth(.node)
    @AppStorage(SearchWidths.key(.java)) var java = SearchWidths.defaultWidth(.java)

    func binding(_ lane: SearchWidths.Lane) -> Binding<Int> {
        switch lane {
        case .python: $python
        case .javascript: $javascript
        case .node: $node
        case .java: $java
        }
    }
    var isDefault: Bool { SearchWidths.Lane.allCases.allSatisfy { binding($0).wrappedValue == SearchWidths.defaultWidth($0) } }
    func restoreDefaults() { for lane in SearchWidths.Lane.allCases { SearchWidths.set(nil, for: lane) } }
}

private extension SearchWidths.Lane {
    /// The runtime's name as source authors know it; the Mac runs JavaScript in Node, not QuickJS.
    var label: String {
        #if os(macOS)
        self == .javascript ? "JavaScript" : title
        #else
        title
        #endif
    }
}

private func widthTitle(_ width: Int, lane: SearchWidths.Lane) -> String {
    width == SearchWidths.defaultWidth(lane) ? L10n.text("%@ (Default)", "\(width)") : "\(width)"
}

#if !os(tvOS)
struct SearchWidthMenu: View {
    private var values = SearchWidthValues()

    var body: some View {
        Menu {
            ForEach(SearchWidths.Lane.allCases) { lane in
                let value = values.binding(lane)
                Picker(selection: value) {
                    ForEach(SearchWidths.choices, id: \.self) { width in Text(widthTitle(width, lane: lane)).tag(width) }
                } label: {
                    Text(lane.label)
                    Text("\(value.wrappedValue)")
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("search.width." + lane.rawValue)
            }
            Divider()
            Button(L10n.text("Restore Defaults")) { values.restoreDefaults() }
                .disabled(values.isDefault)
        } label: {
            Label(L10n.text("Simultaneous Searches"), systemImage: "square.stack.3d.down.right")
        }
        .accessibilityIdentifier("search.width")
    }
}
#else
/// The TV's rows: selecting one moves to the next width, back to 1 after the largest.
struct SearchWidthTVRows: View {
    private var values = SearchWidthValues()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text("Simultaneous Searches")).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 28)
            Text(L10n.text("How many sources of each kind are searched at once. More finds results sooner, but uses more memory and network."))
                .font(.system(size: 22)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 28).padding(.bottom, 8)
            ForEach(SearchWidths.Lane.allCases) { lane in
                let value = values.binding(lane)
                Button {
                    let choices = SearchWidths.choices
                    value.wrappedValue = choices.first { $0 > value.wrappedValue } ?? choices[0]
                } label: {
                    TVSettingsRowLabel(title: lane.label, value: widthTitle(value.wrappedValue, lane: lane))
                }
                .glassRow()
                .accessibilityIdentifier("search.width." + lane.rawValue)
            }
            if !values.isDefault {
                Button { values.restoreDefaults() } label: { TVSettingsRowLabel(title: L10n.text("Restore Defaults")) }
                    .glassRow()
            }
        }
    }
}
#endif
