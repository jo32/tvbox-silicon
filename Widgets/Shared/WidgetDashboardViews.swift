#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// The Dashboard widget's Edit Widget choices (Widgets/Extension/WidgetProviders.swift).
struct WidgetDashboardOptions: Sendable {
    var showLive = true
    var showReading = true
}

/// Dashboard: what to go on with, in one widget. What was on last is the big picture; the followed shows' next episodes
/// and the comics and books being read stand beside or under it, and the favorite channels' logos along the foot.
/// There are no headings for what a picture says by itself, and a list with nothing in it leaves its room to the others.
struct WidgetDashboardView: View {
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings
    @Environment(\.locale) private var locale

    /// One list's rows.
    private struct Shelf: Identifiable {
        let id: WidgetList
        let title: String
        let symbol: String
        let thumb: String
        let link: WidgetLink
        var items: [WidgetItem]
        /// The day leads, in the highlight (My Shows).
        var dayLeads = false
    }
    private struct Line: Identifiable {
        let item: WidgetItem
        let shelf: Shelf
        var id: String { "\(shelf.id) \(item.id)" }
    }

    private var watching: [WidgetItem] { entry.library.items(.watching) }
    private var channels: [WidgetItem] { entry.dashboard.showLive ? entry.library.items(.channels) : [] }

    private var shelves: [Shelf] {
        var shelves: [Shelf] = []
        // Today's airings stand in while no followed show has a next episode, as in the My Shows widget.
        let next = entry.library.items(.upNext).compactMap { entry.dated($0, clock: false, strings: strings, locale: locale) }
        if !next.isEmpty {
            shelves.append(Shelf(id: .upNext, title: strings.text("My Shows"), symbol: "calendar", thumb: "tv", link: .upNext(profile: nil), items: next, dayLeads: true))
        } else {
            let airing = entry.library.items(.airingToday).compactMap { entry.dated($0, clock: true, strings: strings, locale: locale) }
            shelves.append(Shelf(id: .airingToday, title: strings.text("Airing Today"), symbol: "calendar", thumb: "tv", link: .calendar, items: airing, dayLeads: true))
        }
        if entry.dashboard.showReading {
            // One comic and one book first, so neither crowds the other out.
            let comics = entry.library.items(.comics), novels = entry.library.items(.novels)
            shelves.append(Shelf(id: .comics, title: strings.text("Continue Reading"), symbol: "book.fill", thumb: "book.closed",
                                 link: .section(comics.isEmpty ? .novels : .manga),
                                 items: Array([comics.first, novels.first].compactMap { $0 } + comics.dropFirst() + novels.dropFirst())))
        }
        return shelves.filter { !$0.items.isEmpty }
    }

    var body: some View {
        let shelves = shelves
        if watching.isEmpty, shelves.isEmpty, !channels.isEmpty {
            WidgetChannelGrid(entry: entry, family: family)
        } else {
            Group {
                if watching.isEmpty, shelves.isEmpty {
                    placeholder
                } else if shelves.isEmpty, channels.isEmpty || watching.count > 1 {
                    filled(WidgetCards(items: watching, images: entry.images, family: family, symbol: "film", fallback: WidgetLink.section(.home).url))
                } else {
                    board(shelves)
                }
            }
            .privacySensitive()
            .widgetCanvas()
        }
    }

    /// Nothing but what is being watched: its cards, with the channels under them where there's room.
    private func filled(_ cards: WidgetCards) -> some View {
        VStack(spacing: 12) {
            cards
            if family != .systemMedium, !channels.isEmpty { strip(family == .systemLarge ? 4 : 8, height: 36) }
        }
    }

    @ViewBuilder private func board(_ all: [Shelf]) -> some View {
        let (hero, shelves) = lead(all)
        switch family {
        case .systemMedium:
            HStack(spacing: 12) {
                hero.frame(maxWidth: .infinity)
                side(shelves).frame(maxWidth: .infinity)
            }
        case .systemExtraLarge:
            HStack(spacing: 16) {
                hero.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 14) {
                    columns(shelves, rows: 3, height: channels.isEmpty ? 84 : 68)
                    // One row or none: more of what is being watched under it.
                    if watching.count > 1, (shelves.map(\.items.count).max() ?? 0) <= (shelves.count > 1 ? 1 : 2) {
                        WidgetCards(items: Array(watching.dropFirst()), images: entry.images, family: .systemMedium, symbol: "film", fallback: WidgetLink.section(.home).url)
                    } else {
                        Spacer(minLength: 0)
                    }
                    strip(6, height: 40)
                }
                .frame(maxWidth: .infinity)
            }
        default:
            VStack(alignment: .leading, spacing: 12) {
                hero
                columns(shelves, rows: 2, height: 50)
                strip(4, height: 36)
            }
        }
    }

    /// The big card, and what is left for the rows: what was on last, or the first thing there is.
    private func lead(_ shelves: [Shelf]) -> (WidgetHeroCard, [Shelf]) {
        if let item = watching.first {
            return (WidgetHeroCard(item: item, images: entry.images, symbol: "film", fallback: WidgetLink.section(.home).url, narrow: family == .systemMedium), shelves)
        }
        var rest = shelves
        let item = rest[0].items.removeFirst(), shelf = shelves[0]
        // A medium widget's card is as good as square: no room for a cover beside the words.
        return (WidgetHeroCard(item: item, images: entry.images, symbol: shelf.thumb, fallback: shelf.link.url,
                               portrait: family != .systemMedium, highlightsSubtitle: shelf.dayLeads, narrow: family == .systemMedium), rest.filter { !$0.items.isEmpty })
    }

    // MARK: Rows

    /// Two columns: a list each, or one list across both.
    @ViewBuilder private func columns(_ shelves: [Shelf], rows: Int, height: CGFloat) -> some View {
        if let first = shelves.first {
            HStack(alignment: .top, spacing: 14) {
                if shelves.count > 1 {
                    ForEach(shelves.prefix(2)) { shelf in
                        VStack(alignment: .leading, spacing: 8) {
                            heading(shelf)
                            ForEach(shelf.items.prefix(rows)) { row(Line(item: $0, shelf: shelf), height: height) }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        heading(first)
                        ForEach(0..<min(rows, (first.items.count + 1) / 2), id: \.self) { line in
                            HStack(spacing: 14) {
                                ForEach(0..<2, id: \.self) { column in
                                    if let item = first.items.widgetElement(line * 2 + column) {
                                        row(Line(item: item, shelf: first), height: height)
                                    } else {
                                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Beside a medium widget's card: the next of each list in turn, then the channels.
    private func side(_ shelves: [Shelf]) -> some View {
        let count = channels.isEmpty ? 3 : 2
        let lines = (0..<count).flatMap { index in shelves.compactMap { shelf in shelf.items.widgetElement(index).map { Line(item: $0, shelf: shelf) } } }.prefix(count)
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(lines) { row($0, height: 40) }
            if lines.count < count { Spacer(minLength: 0) }
            strip(3, height: 36)
        }
    }

    private func heading(_ shelf: Shelf) -> some View {
        Link(destination: shelf.link.url) { WidgetHeader(title: shelf.title, symbol: shelf.symbol) }
    }

    private func row(_ line: Line, height: CGFloat) -> some View {
        Link(destination: line.item.url ?? line.shelf.link.url) {
            WidgetDashboardRow(item: line.item, images: entry.images, symbol: line.shelf.thumb, height: height, dayLeads: line.shelf.dayLeads)
        }
    }

    // MARK: Channels

    @ViewBuilder private func strip(_ count: Int, height: CGFloat) -> some View {
        if !channels.isEmpty {
            HStack(spacing: 8) {
                ForEach(channels.prefix(count)) { channel in
                    Link(destination: channel.url ?? WidgetLink.section(.live).url) {
                        WidgetChannelLogo(item: channel, images: entry.images).accessibilityElement().accessibilityLabel(channel.title)
                    }
                }
                // One or two channels keep a tile's size.
                ForEach(0..<max(0, 3 - channels.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
            }
            .frame(height: height)
        }
    }

    // MARK: Nothing to show

    @ViewBuilder private var placeholder: some View {
        let compact = family == .systemMedium, symbol = "rectangle.grid.2x2.fill"
        if entry.library.isLocked(.watching) {
            WidgetEmptyState(symbol: "lock.fill", title: strings.text("Locked"), message: strings.text("Open Yingxia to unlock."), compact: compact)
        } else if entry.library.isEmpty {
            WidgetEmptyState(symbol: symbol, title: strings.text("Open Yingxia to set up this widget."), message: nil, compact: compact)
        } else {
            WidgetEmptyState(symbol: symbol, title: strings.text("Nothing here yet"),
                             message: strings.text("Watch, follow or read something and it shows up here."), compact: compact)
        }
    }
}

/// A cover with the day and the episode, or the chapter and how far through.
private struct WidgetDashboardRow: View {
    let item: WidgetItem
    let images: WidgetImageSet
    let symbol: String
    let height: CGFloat
    let dayLeads: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    var body: some View {
        HStack(spacing: 9) {
            WidgetThumb(item: item, images: images, symbol: symbol).frame(height: height)
            VStack(alignment: .leading, spacing: 2) {
                if dayLeads, let day = item.subtitle {
                    Text(day).font(.system(size: 11, weight: .bold)).foregroundStyle(palette.accent(scheme)).lineLimit(1).widgetAccentable()
                }
                Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                // A low row has room for two lines.
                if let detail = dayLeads ? item.caption : item.subtitle, !detail.isEmpty, height > 44 || !dayLeads {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                if !dayLeads, let progress = item.progress {
                    WidgetProgressBar(value: progress, height: 3).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
#endif
