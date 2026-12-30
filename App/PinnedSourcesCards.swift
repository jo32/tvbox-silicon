import SwiftUI
import TVCore

/// Watch Now's pinned sources (#10538): a grid of cards, or folded into one row of icons that scrolls sideways, where every
/// source is still one press away. The choice is kept, and is the same on every layout of the page.
enum PinnedSourcesFold {
    static let key = "watchNow.pinnedSourcesCollapsed"
    /// Two compact cards per row on iPhone (#10839), matching All Sources' Two Columns option (#5792).
    static let twoColumnsKey = "watchNow.pinnedSourcesTwoColumns"
    /// Folding is offered once the cards take more than one row; `width` is nil until the page has been measured.
    static func offered(_ count: Int, width: CGFloat?, twoColumns: Bool = false) -> Bool {
        guard let width, width > 0 else { return count > (twoColumns ? 2 : 1) }
        let fit = max(1, Int((width + Layout.cardSpacing) / (Layout.cardMin + Layout.cardSpacing)))
        return count > (twoColumns ? max(2, fit) : fit)
    }
}

struct PinnedSourcesCards<Heading: View>: View {
    let pinned: [Site]
    let config: Subscription
    /// The page's margin, which the row scrolls through; 0 where the page has set its own.
    var gutter = DiscoverLayout.gutter
    var spacing: CGFloat = 0
    /// The heading is Discover's: words at the top of a taller line, with an arrow at its end that the fold button leaves room for.
    var discoverHeading = false
    @ViewBuilder let heading: () -> Heading
    @StoredSetting(PinnedSourcesFold.key) private var collapsed = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StoredSetting(PinnedSourcesFold.twoColumnsKey) private var twoAcross = false
    private var compactGrid: Bool { sizeClass == .compact && twoAcross }
    #else
    private let compactGrid = false
    #endif
    @State private var width: CGFloat?
    #if os(tvOS)
    @FocusState private var focus: String?
    #endif

    private var folds: Bool { PinnedSourcesFold.offered(pinned.count, width: width, twoColumns: compactGrid) }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            #if os(tvOS)
            heading()
            #else
            heading().overlay(alignment: discoverHeading ? .topTrailing : .trailing) {
                HStack(spacing: 8) {
                    #if os(iOS)
                    if sizeClass == .compact, pinned.count > 1, !(folds && collapsed) {
                        twoColumnsToggle
                    }
                    #endif
                    if folds { fold }
                }
                // Centred on the words: half the difference between the button and their line.
                .padding(.trailing, gutter + (discoverHeading ? 22 : 0))
                .offset(y: discoverHeading ? (DiscoverLayout.heading * 1.2 - 26) / 2 : 0)
            }
            #endif
            if folds, collapsed {
                row.transition(ContinuousMotion.panelTransition)
            } else {
                grid.transition(ContinuousMotion.panelTransition)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 - gutter * 2 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.pinnedSources")
    }

    private var grid: some View {
        let columns = compactGrid
            ? [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
            : Layout.cardColumns
        let spacing: CGFloat = compactGrid ? 10 : Layout.cardSpacing
        return LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(pinned) { site in card(site) { SiteCard(site: site, marksPinned: false, compact: compactGrid) } }
        }
        .padding(.horizontal, gutter)
        #if os(tvOS)
        .padding(.vertical, 24)
        .focusSection()
        #endif
    }

    @ViewBuilder private var row: some View {
        #if os(tvOS)
        WatchNowTVRow(gutter: gutter) { tiles }
        #else
        DiscoverRail {
            // The icons, not the wider room for their names, line up with the heading.
            LazyHStack(alignment: .top, spacing: PinnedSourceTile.spacing) { tiles }.padding(.horizontal, gutter - PinnedSourceTile.inset)
        }
        // A page that set its own margin: the row still scrolls out to the edges of the screen.
        .scrollClipDisabled(gutter == 0)
        #endif
    }

    private var tiles: some View {
        ForEach(pinned) { site in card(site) { PinnedSourceTile(site: site) } }
    }

    private func card(_ site: Site, @ViewBuilder label: @escaping () -> some View) -> some View {
        RouteLink { SiteView(site: site, origin: config.origin, jarURL: config.spiderURL) } label: { label() }
            .tileButton()
            .contextMenu {
                #if os(tvOS)
                // In the card's menu, not a button on the heading: the remote would have to pass it on every way through.
                if folds {
                    Button { toggle(keeping: site) } label: {
                        Label(foldTitle, menuIcon: collapsed ? "square.grid.2x2" : "rectangle.grid.1x2")
                    }
                }
                #endif
                #if os(iOS)
                if sizeClass == .compact, pinned.count > 1 {
                    Toggle(L10n.text("Two Columns"), menuIcon: "square.grid.2x2", isOn: $twoAcross)
                }
                #endif
                PinSourceButton(site: site, origin: config.origin)
            }
            #if os(tvOS)
            .focused($focus, equals: site.key)
            #endif
            .accessibilityIdentifier("home.pinned." + site.key)
    }

    private var foldTitle: String { L10n.text(collapsed ? "Show as Cards" : "Show in One Row") }

    #if os(tvOS)
    private func toggle(keeping site: Site) {
        withAnimation(ContinuousMotion.settle) { collapsed.toggle() }
        // The card that was chosen is another view now; focus goes to the one in its place.
        Task { focus = site.key }
    }
    #else
    #if os(iOS)
    private var twoColumnsToggle: some View {
        Button { withAnimation(ContinuousMotion.settle) { twoAcross.toggle() } } label: {
            Image(systemName: twoAcross ? "rectangle.grid.1x2" : "square.grid.2x2")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                .frame(width: 26, height: 26).background(.quaternary, in: Circle())
                .padding(9).contentShape(Rectangle()).padding(-9)
        }
        .buttonStyle(.plain)
        .help(L10n.text("Two Columns"))
        .accessibilityLabel(L10n.text("Two Columns"))
        .accessibilityAddTraits(twoAcross ? .isSelected : [])
        .accessibilityIdentifier("home.pinnedSources.twoColumns")
    }
    #endif

    private var fold: some View {
        Button { withAnimation(ContinuousMotion.settle) { collapsed.toggle() } } label: {
            Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(collapsed ? 180 : 0))
                .frame(width: 26, height: 26).background(.quaternary, in: Circle())
                // A finger's size, without making the heading taller.
                .padding(9).contentShape(Rectangle()).padding(-9)
        }
        .buttonStyle(.plain)
        .help(foldTitle)
        .accessibilityLabel(foldTitle)
        .accessibilityIdentifier("home.pinnedSources.toggle")
    }
    #endif
}

/// A pinned source in the folded row: its icon over its name.
private struct PinnedSourceTile: View {
    @Environment(\.isFocused) private var isFocused
    let site: Site
    #if os(tvOS)
    static let spacing: CGFloat = 32
    private let icon: CGFloat = 96, width: CGFloat = 190, text: CGFloat = 24
    #elseif os(macOS)
    static let spacing: CGFloat = 12
    private static let icon: CGFloat = 52, width: CGFloat = 80
    static let inset = (width - icon) / 2
    private let icon = Self.icon, width = Self.width, text: CGFloat = 12
    #else
    static let spacing: CGFloat = 8
    private static let icon: CGFloat = 56, width: CGFloat = 76
    static let inset = (width - icon) / 2
    private let icon = Self.icon, width = Self.width, text: CGFloat = 12
    #endif
    var body: some View {
        let label = SourceLabel(site.name)
        VStack(spacing: icon * 0.13) {
            SourceIcon(site: site, label: label, size: icon).growsIntoPage(cornerRadius: icon * 0.26, panel: false)
            Text(label.parts[0]).font(.system(size: text, weight: .medium)).lineLimit(1)
                #if os(tvOS)
                .foregroundStyle(isFocused ? Color.black : Color.primary)
                #endif
        }
        .frame(width: width)
        #if os(tvOS)
        .padding(.vertical, 20).padding(.horizontal, 8)
        .background { TileSurface(focused: isFocused, radius: 28) }
        #endif
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
