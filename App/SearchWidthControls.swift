import SwiftUI
import TVCore

/// How many sources of each runtime a search asks at once (`SearchWidths`), each set on its own. On iPhone, iPad and
/// the Mac it is a submenu of the search page's View Options; on the TV, a row in Sources to Search opens its own
/// pages.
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
/// What Sources to Search shows on the TV: its sources, or one of the Simultaneous Searches pages in their place.
/// Pages swap inside the one sheet rather than presenting another over it (#272: presentations hang on tvOS 27).
enum SearchWidthTVPage: Hashable {
    /// The four runtimes and their widths.
    case lanes
    /// One runtime's widths to choose from.
    case choices(SearchWidths.Lane)
}

private extension SearchWidths.Lane {
    /// The runtime in a few letters, for the summary under the Simultaneous Searches row.
    var shortLabel: String {
        switch self {
        case .python: "Python"
        case .javascript: "JS"
        case .node: "Node"
        case .java: "Java"
        }
    }
}

/// The row in Sources to Search's left column that opens Simultaneous Searches. Under its title: "Default", or each
/// runtime set otherwise with its width.
struct SearchWidthTVEntry: View {
    private var values = SearchWidthValues()
    let open: () -> Void

    private var summary: String {
        if values.isDefault { return L10n.text("Default") }
        return SearchWidths.Lane.allCases.compactMap { lane in
            let width = values.binding(lane).wrappedValue
            return width == SearchWidths.defaultWidth(lane) ? nil : "\(lane.shortLabel) \(width)"
        }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Simultaneous Searches")).font(.system(size: 27, weight: .semibold))
                    Text(summary).font(.system(size: 22)).foregroundStyle(.secondary).monospacedDigit()
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 22, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .glassRow()
        .accessibilityIdentifier("search.width")
    }
}

/// Simultaneous Searches: one row per runtime with its width, as a page of Settings. Selecting one opens its choices.
struct SearchWidthTVLanes: View {
    private var values = SearchWidthValues()
    /// The row focused on arrival: the runtime whose choices were just closed, else the first.
    var returning: SearchWidths.Lane?
    let choose: (SearchWidths.Lane) -> Void
    @FocusState private var focused: SearchWidths.Lane?

    var body: some View {
        let first = returning ?? SearchWidths.Lane.allCases[0]
        SearchTVColumns {
            SearchTVHeading(symbol: "square.stack.3d.down.right", title: L10n.text("Simultaneous Searches"),
                            note: L10n.text("How many sources of each kind are searched at once. More finds results sooner, but uses more memory and network."))
        } rows: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SearchWidths.Lane.allCases) { lane in
                    Button { choose(lane) } label: {
                        TVSettingsRowLabel(title: lane.label, value: widthTitle(values.binding(lane).wrappedValue, lane: lane), chevron: true)
                    }
                    .glassRow()
                    .focused($focused, equals: lane)
                    .accessibilityIdentifier("search.width." + lane.rawValue)
                }
                if !values.isDefault {
                    // Its row goes once it has run, so focus moves up to the first runtime rather than out of the list.
                    Button { values.restoreDefaults(); focused = SearchWidths.Lane.allCases[0] } label: {
                        TVSettingsRowLabel(title: L10n.text("Restore Defaults"))
                    }
                    .glassRow()
                    .padding(.top, 36)
                    .accessibilityIdentifier("search.width.restore")
                }
            }
        }
        .defaultFocus($focused, first)
        .onAppear { focused = first }
    }
}

/// One runtime's widths, as a Settings choice list: a tick on the current one, "(Default)" beside the default. Picking
/// one sets it and goes back to the runtimes.
struct SearchWidthTVChoices: View {
    private var values = SearchWidthValues()
    let lane: SearchWidths.Lane
    let done: () -> Void
    @FocusState private var focused: Int?

    var body: some View {
        let current = values.binding(lane).wrappedValue
        // A width set from the command line may be none of the choices: focus the default then.
        let first = SearchWidths.choices.contains(current) ? current : SearchWidths.defaultWidth(lane)
        SearchTVColumns {
            SearchTVHeading(symbol: "square.stack.3d.down.right", caption: L10n.text("Simultaneous Searches"), title: lane.label)
        } rows: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SearchWidths.choices, id: \.self) { width in
                    Button { values.binding(lane).wrappedValue = width; done() } label: {
                        TVSettingsRowLabel(title: widthTitle(width, lane: lane)) {
                            if width == current { Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold)) }
                        }
                    }
                    .glassRow()
                    .focused($focused, equals: width)
                    .accessibilityAddTraits(width == current ? [.isSelected] : [])
                    .accessibilityIdentifier("search.width.choice.\(width)")
                }
            }
        }
        .defaultFocus($focused, first)
        .onAppear { focused = first }
    }
}
#endif
