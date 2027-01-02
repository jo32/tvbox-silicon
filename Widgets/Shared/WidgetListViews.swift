#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// What a "continue" list widget is about: Continue Watching, the two Continue Reading widgets and Up Next.
struct WidgetListSpec {
    let list: WidgetList
    let title: String
    let symbol: String
    let thumbSymbol: String
    let emptyTitle: String
    let emptyMessage: String
    /// Where the widget leads when it has nothing (or its heading is tapped).
    let fallback: WidgetLink
    var ratio: CGFloat = 2.0 / 3.0
    /// Up Next: the item's subtitle ("Tonight") is the news, so it comes first, in the highlight.
    var highlightsSubtitle = false

    static func watching(_ strings: WidgetStrings) -> WidgetListSpec {
        WidgetListSpec(list: .watching, title: strings.text("Continue Watching"), symbol: "play.circle.fill", thumbSymbol: "film",
                       emptyTitle: strings.text("Nothing to continue"),
                       emptyMessage: strings.text("Start watching something and it shows up here."), fallback: .section(.home))
    }

    static func comics(_ strings: WidgetStrings) -> WidgetListSpec {
        WidgetListSpec(list: .comics, title: strings.text("Continue Reading"), symbol: "book.pages.fill", thumbSymbol: "book.closed",
                       emptyTitle: strings.text("No comics in progress"),
                       emptyMessage: strings.text("Comics you read show up here."), fallback: .section(.manga))
    }

    static func novels(_ strings: WidgetStrings) -> WidgetListSpec {
        WidgetListSpec(list: .novels, title: strings.text("Continue Reading"), symbol: "text.book.closed.fill", thumbSymbol: "text.book.closed",
                       emptyTitle: strings.text("No books in progress"),
                       emptyMessage: strings.text("Books you read show up here."), fallback: .section(.novels))
    }

    static func upNext(_ strings: WidgetStrings, airing: Bool) -> WidgetListSpec {
        WidgetListSpec(list: airing ? .airingToday : .upNext, title: airing ? strings.text("Airing Today") : strings.text("My Shows"),
                       symbol: "calendar", thumbSymbol: "tv", emptyTitle: strings.text("Nothing coming up"),
                       emptyMessage: strings.text("Follow a show in Discover to see its next episodes."),
                       fallback: airing ? .calendar : .upNext(profile: nil), highlightsSubtitle: true)
    }
}

/// A continue list in any family: one big item (small), cards (medium, large, extra large, `WidgetCards`), and the
/// Lock Screen's ring, card and line.
struct WidgetListView: View {
    let spec: WidgetListSpec
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings
    @Environment(\.locale) private var locale

    private var items: [WidgetItem] {
        let items = entry.library.items(spec.list)
        switch spec.list {
        case .upNext: return items.compactMap { entry.dated($0, clock: false, strings: strings, locale: locale) }
        case .airingToday: return items.compactMap { entry.dated($0, clock: true, strings: strings, locale: locale) }
        default: return items
        }
    }
    private var locked: Bool { entry.library.isLocked(spec.list) }

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular: WidgetAccessoryCircular(item: items.first, symbol: spec.symbol, fallback: spec.fallback)
        case .accessoryRectangular: WidgetAccessoryRectangular(spec: spec, item: items.first, locked: locked)
        case .accessoryInline: WidgetAccessoryInline(spec: spec, item: items.first, count: items.count)
        #endif
        case .systemSmall: small
        default: list
        }
    }

    @ViewBuilder private var small: some View {
        if let item = items.first {
            WidgetHero(item: item, images: entry.images, symbol: spec.symbol, thumbSymbol: spec.thumbSymbol,
                       highlightsSubtitle: spec.highlightsSubtitle)
        } else {
            placeholder(compact: true).widgetCanvas().widgetURL(spec.fallback.url)
        }
    }

    @ViewBuilder private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            Link(destination: spec.fallback.url) {
                WidgetHeader(title: spec.title, symbol: spec.symbol)
            }
            if items.isEmpty {
                placeholder(compact: family == .systemMedium)
            } else {
                WidgetCards(items: items, images: entry.images, family: family, symbol: spec.thumbSymbol, fallback: spec.fallback.url,
                            portrait: spec.list != .watching, highlightsSubtitle: spec.highlightsSubtitle)
            }
        }
        .privacySensitive()
        .widgetCanvas()
    }

    @ViewBuilder private func placeholder(compact: Bool) -> some View {
        if locked {
            WidgetEmptyState(symbol: "lock.fill", title: strings.text("Locked"), message: strings.text("Open Yingxia to unlock."), compact: compact)
        } else if entry.library.isEmpty {
            WidgetEmptyState(symbol: spec.symbol, title: strings.text("Open Yingxia to set up this widget."), message: nil, compact: compact)
        } else {
            WidgetEmptyState(symbol: spec.symbol, title: spec.emptyTitle, message: spec.emptyMessage, compact: compact)
        }
    }
}

/// The small size: the item's picture across the whole widget, its name and progress over it.
struct WidgetHero: View {
    let item: WidgetItem
    let images: WidgetImageSet
    let symbol: String
    let thumbSymbol: String
    var highlightsSubtitle = false
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetGallery) private var gallery

    private var onPicture: Bool { showsBackground || gallery }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: symbol).font(.system(size: 15, weight: .bold)).widgetAccentable()
                .shadow(color: .black.opacity(onPicture ? 0.35 : 0), radius: 3)
            Spacer(minLength: 0)
            if highlightsSubtitle, let subtitle = item.subtitle {
                Text(subtitle).font(.system(size: 12, weight: .bold)).lineLimit(1).widgetAccentable()
            }
            Text(item.title).font(.system(size: 15, weight: .bold)).lineLimit(2)
            if !highlightsSubtitle, let subtitle = item.subtitle {
                Text(subtitle).font(.system(size: 12, weight: .medium)).opacity(0.85).lineLimit(1)
            } else if highlightsSubtitle, let caption = item.caption {
                Text(caption).font(.system(size: 12, weight: .medium)).opacity(0.85).lineLimit(1)
            }
            if let progress = item.progress {
                WidgetProgressBar(value: progress, tint: onPicture ? .white : nil).padding(.top, 4)
            }
        }
        .foregroundStyle(onPicture ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .privacySensitive()
        .modifier(WidgetSurface(padding: 14) {
            ZStack {
                WidgetCanvas()
                WidgetArtwork(image: images[item.image], title: item.title, symbol: thumbSymbol)
                LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .clear, location: 0.3),
                                       .init(color: .black.opacity(0.35), location: 0.55), .init(color: .black.opacity(0.85), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        })
        .widgetURL(item.url)
    }
}

/// A list row: thumbnail, name, episode or chapter, and how far through.
struct WidgetRow: View {
    let item: WidgetItem
    let images: WidgetImageSet
    let symbol: String
    var ratio: CGFloat = 2.0 / 3.0
    var height: CGFloat = 52
    var highlightsSubtitle = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    /// A short caption ("12/40") sits next to the progress bar; a longer one (a source's name) joins the subtitle.
    private var shortCaption: String? { item.caption.flatMap { $0.count <= 7 && item.progress != nil ? $0 : nil } }
    private var detail: String? {
        let parts = [item.subtitle, shortCaption == nil ? item.caption : nil].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            WidgetThumb(item: item, images: images, symbol: symbol, ratio: ratio, radius: 5).frame(height: height)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 12, weight: highlightsSubtitle ? .semibold : .regular))
                        .foregroundStyle(highlightsSubtitle ? AnyShapeStyle(palette.accent(scheme)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
                if let progress = item.progress {
                    HStack(spacing: 6) {
                        WidgetProgressBar(value: progress)
                        if let shortCaption {
                            Text(shortCaption).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension YingxiaEntry {
    /// Up Next's day ("Today", "Tomorrow", "Thu") and today's airing times, worked out for the entry's moment, so they
    /// stay right on the days after the app last wrote them. Episodes that are past drop out.
    func dated(_ item: WidgetItem, clock: Bool, strings: WidgetStrings, locale: Locale) -> WidgetItem? {
        guard let day = item.date else { return item }
        let calendar = Calendar.current
        var item = item
        if clock {
            guard calendar.isDate(day, inSameDayAs: self.date) else { return nil }
            item.caption = [item.subtitle, item.caption].compactMap { $0 }.joined(separator: " \u{00B7} ")
            item.subtitle = day.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        } else {
            guard day >= calendar.startOfDay(for: self.date) else { return nil }
            item.subtitle = dayName(day, strings: strings, locale: locale)
        }
        return item
    }

    private func dayName(_ date: Date, strings: WidgetStrings, locale: Locale) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: self.date) { return strings.text("Today") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: self.date), calendar.isDate(date, inSameDayAs: tomorrow) {
            return strings.text("Tomorrow")
        }
        if date.timeIntervalSince(self.date) < 6 * 86400 { return date.formatted(.dateTime.weekday(.abbreviated).locale(locale)) }
        return date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
    }
}

extension Array {
    func widgetElement(_ index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
#endif
