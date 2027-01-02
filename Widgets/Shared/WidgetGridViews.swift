#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// Favorites: a wall of posters.
struct WidgetPosterWall: View {
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings

    private var items: [WidgetItem] { entry.library.items(.favorites) }
    private var columns: Int { family == .systemExtraLarge ? 7 : 4 }
    private var rows: Int { family == .systemMedium ? 1 : 2 }
    private var titled: Bool { family != .systemMedium }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Link(destination: WidgetLink.section(.favorites).url) {
                WidgetHeader(title: strings.text("Favorites"), symbol: "heart.fill")
            }
            if items.isEmpty {
                WidgetShelfPlaceholder(entry: entry, list: .favorites, symbol: "heart.fill", title: strings.text("No favorites yet"),
                                       message: strings.text("Add favorites in Yingxia and they show up here."))
            } else {
                // Rows of posters, centred in the space under the heading.
                let shown = min(rows, (items.count + columns - 1) / columns)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(0..<shown, id: \.self) { line in
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(0..<columns, id: \.self) { column in
                                if let item = items.widgetElement(line * columns + column) {
                                    poster(item).frame(maxWidth: .infinity)
                                } else {
                                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .privacySensitive()
        .widgetCanvas()
    }

    private func poster(_ item: WidgetItem) -> some View {
        Link(destination: item.url ?? WidgetLink.section(.favorites).url) {
            VStack(alignment: .leading, spacing: 3) {
                WidgetThumb(item: item, images: entry.images, symbol: "film")
                if titled {
                    Text(item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                }
            }
        }
    }
}

/// Live TV: favorite channels as logo tiles.
struct WidgetChannelGrid: View {
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings

    private var items: [WidgetItem] { entry.library.items(.channels) }
    private var columns: Int { family == .systemSmall ? 2 : 4 }
    private var rows: Int { family == .systemLarge ? 4 : 2 }
    private var tileHeight: CGFloat {
        switch family {
        case .systemSmall: 52
        case .systemLarge: 58
        default: 36
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if family != .systemSmall || items.isEmpty {
                Link(destination: WidgetLink.section(.live).url) {
                    WidgetHeader(title: strings.text("Live TV"), symbol: "antenna.radiowaves.left.and.right")
                }
            }
            if items.isEmpty {
                WidgetShelfPlaceholder(entry: entry, list: .channels, symbol: "tv", title: strings.text("No favorite channels"),
                                       message: strings.text("Favorite a channel in Live TV to see it here."))
            } else {
                // Tiles keep their size; a few channels sit at the top of a large widget rather than stretch.
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<min(rows, (items.count + columns - 1) / columns), id: \.self) { line in
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(0..<columns, id: \.self) { column in
                                if let item = items.widgetElement(line * columns + column) {
                                    tile(item).frame(maxWidth: .infinity)
                                } else {
                                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .privacySensitive()
        .widgetCanvas(padding: family == .systemSmall ? 12 : 16)
        .widgetURL(family == .systemSmall ? WidgetLink.section(.live).url : nil)
    }

    private func tile(_ item: WidgetItem) -> some View {
        let content = VStack(spacing: 3) {
            WidgetChannelLogo(item: item, images: entry.images).frame(height: tileHeight)
            Text(item.title).font(.system(size: 10, weight: .medium)).lineLimit(1).foregroundStyle(.secondary)
        }
        return Group {
            if family == .systemSmall { content } else { Link(destination: item.url ?? WidgetLink.section(.live).url) { content } }
        }
    }
}

/// A channel's logo on a tile, as wide as it is given.
struct WidgetChannelLogo: View {
    let item: WidgetItem
    let images: WidgetImageSet
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.panel(scheme).opacity(scheme == .dark ? 1 : 0.9))
            if let image = images[item.image] {
                Image(decorative: image, scale: 1).resizable().widgetPicture().aspectRatio(contentMode: .fit).padding(6)
            } else {
                // No logo: the name's first word ("CCTV-5", "Phoenix"; a Chinese name whole), shrunk to fit.
                Text(item.title.split(separator: " ").first.map(String.init) ?? item.title)
                    .font(.system(size: 13, weight: .bold)).lineLimit(1).minimumScaleFactor(0.5)
                    .foregroundStyle(palette.accent(scheme)).padding(.horizontal, 5)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// A grid widget's empty, locked or not-yet-set-up state.
struct WidgetShelfPlaceholder: View {
    let entry: YingxiaEntry
    let list: WidgetList
    let symbol: String
    let title: String
    let message: String
    @Environment(\.widgetStrings) private var strings

    var body: some View {
        if entry.library.isLocked(list) {
            WidgetEmptyState(symbol: "lock.fill", title: strings.text("Locked"), message: strings.text("Open Yingxia to unlock."), compact: true)
        } else if entry.library.isEmpty {
            WidgetEmptyState(symbol: symbol, title: strings.text("Open Yingxia to set up this widget."), message: nil, compact: true)
        } else {
            WidgetEmptyState(symbol: symbol, title: title, message: message, compact: true)
        }
    }
}

#if os(iOS)
/// Lock Screen ring: how far through the first item, or the widget's symbol.
struct WidgetAccessoryCircular: View {
    let item: WidgetItem?
    let symbol: String
    let fallback: WidgetLink

    var body: some View {
        Group {
            if let progress = item?.progress {
                Gauge(value: progress) { Image(systemName: symbol) } currentValueLabel: {
                    Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                }
                .gaugeStyle(.accessoryCircularCapacity)
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                }
            }
        }
        .widgetAccentable()
        .modifier(WidgetSurface(padding: 0) { Color.clear })
        .widgetURL(item?.url ?? fallback.url)
    }
}

/// Lock Screen card: the widget's name, the first item and its progress.
struct WidgetAccessoryRectangular: View {
    let spec: WidgetListSpec
    let item: WidgetItem?
    let locked: Bool
    @Environment(\.widgetStrings) private var strings

    var body: some View {
        // Three lines at most: the heading (Up Next's day stands in for it), the title, then progress or a detail.
        let heading = !locked && spec.highlightsSubtitle ? item?.subtitle ?? spec.title : spec.title
        VStack(alignment: .leading, spacing: 1) {
            Label(heading, systemImage: spec.symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1).widgetAccentable()
            if locked {
                Text(strings.text("Locked")).font(.headline)
            } else if let item {
                Text(item.title).font(.headline).lineLimit(1).privacySensitive()
                if let progress = item.progress {
                    Gauge(value: progress) { EmptyView() }.gaugeStyle(.accessoryLinearCapacity).padding(.top, 2)
                } else if !spec.highlightsSubtitle, let subtitle = item.subtitle {
                    Text(subtitle).font(.system(size: 13)).lineLimit(1).privacySensitive()
                } else if spec.highlightsSubtitle, let caption = item.caption {
                    Text(caption).font(.system(size: 13)).lineLimit(1)
                }
            } else {
                Text(spec.emptyTitle).font(.system(size: 14, weight: .medium)).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WidgetSurface(padding: 0) { Color.clear })
        .widgetURL(item?.url ?? spec.fallback.url)
    }
}

/// Lock Screen line, above the clock.
struct WidgetAccessoryInline: View {
    let spec: WidgetListSpec
    let item: WidgetItem?
    let count: Int

    var body: some View {
        let text: String = if let item {
            spec.highlightsSubtitle ? [item.subtitle, item.title].compactMap { $0 }.joined(separator: " · ")
                : [item.title, item.subtitle].compactMap { $0 }.joined(separator: " · ")
        } else { spec.emptyTitle }
        Label(text, systemImage: spec.symbol)
            .privacySensitive()
            .modifier(WidgetSurface(padding: 0) { Color.clear })
            .widgetURL(item?.url ?? spec.fallback.url)
    }
}
#endif
#endif
