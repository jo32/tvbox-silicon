#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// The Dashboard widget's Edit Widget choices (Widgets/Extension/WidgetProviders.swift). The defaults show
/// everything at the standard density, so a widget added before an option existed keeps its look.
struct WidgetDashboardOptions: Sendable {
    var showLive = true
    var showReading = true
    var compact = false
}

/// Dashboard: the library at a glance — today's airings, followed shows and continue watching counted at the top,
/// the title being watched as a hero, then My Shows, Live TV and reading rows. Every number and row is a deep
/// link; a row with nothing in it is left out. It reads the same snapshot lists as the single-list widgets, so
/// nothing new is written to the container for it.
struct WidgetDashboardView: View {
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    private var options: WidgetDashboardOptions { entry.dashboard }
    private var watching: [WidgetItem] { entry.library.items(.watching) }
    private var channels: [WidgetItem] { options.showLive ? entry.library.items(.channels) : [] }
    private var reading: [WidgetItem] {
        guard options.showReading else { return [] }
        // One comic and one book first, so neither shelf crowds the other out of the row.
        let comics = entry.library.items(.comics), novels = entry.library.items(.novels)
        return Array([comics.first, novels.first].compactMap { $0 } + comics.dropFirst() + novels.dropFirst())
    }
    /// Followed shows whose next episode hasn't aired yet (the snapshot can be days old).
    private var upNext: [WidgetItem] {
        let start = Calendar.current.startOfDay(for: entry.date)
        return entry.library.items(.upNext).filter { ($0.date ?? entry.date) >= start }
    }
    private var airingToday: [WidgetItem] {
        entry.library.items(.airingToday).filter { $0.date.map { Calendar.current.isDate($0, inSameDayAs: entry.date) } ?? true }
    }
    private var locked: Bool { entry.library.profileLocked }
    private var isEmpty: Bool { watching.isEmpty && upNext.isEmpty && airingToday.isEmpty && channels.isEmpty && reading.isEmpty }
    private var gap: CGFloat { options.compact ? 6 : 9 }

    var body: some View {
        VStack(alignment: .leading, spacing: gap) {
            Link(destination: WidgetLink.section(.home).url) {
                WidgetHeader(title: strings.text("Dashboard"), symbol: "rectangle.grid.2x2.fill")
            }
            if locked {
                WidgetEmptyState(symbol: "lock.fill", title: strings.text("Locked"),
                                 message: strings.text("Open Yingxia to unlock."), compact: family == .systemMedium)
            } else if entry.library.isEmpty {
                WidgetEmptyState(symbol: "rectangle.grid.2x2.fill", title: strings.text("Open Yingxia to set up this widget."),
                                 message: nil, compact: family == .systemMedium)
            } else if isEmpty {
                WidgetEmptyState(symbol: "rectangle.grid.2x2.fill", title: strings.text("Nothing here yet"),
                                 message: strings.text("Watch, follow or read something and it shows up here."),
                                 compact: family == .systemMedium)
            } else {
                stats
                if family == .systemExtraLarge {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: gap) { hero; upNextRow(limit: 2) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: gap) { liveRow(limit: 6); readingRow(limit: 2) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    hero
                    if family != .systemMedium {
                        upNextRow(limit: options.compact ? 3 : 2)
                        liveRow(limit: 4)
                        readingRow(limit: 3)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .privacySensitive()
        .widgetCanvas(padding: family == .systemMedium ? 14 : 16)
    }

    // MARK: Top counts

    private var stats: some View {
        HStack(spacing: 8) {
            stat(count: airingToday.count, label: strings.text("Airing Today"), symbol: "calendar",
                 destination: WidgetLink.calendar.url)
            stat(count: upNext.count, label: strings.text("My Shows"), symbol: "tv",
                 destination: WidgetLink.upNext(profile: nil).url)
            stat(count: watching.count, label: strings.text("Watching"), symbol: "play.circle.fill",
                 destination: WidgetLink.section(.home).url)
        }
    }

    private func stat(count: Int, label: String, symbol: String, destination: URL) -> some View {
        Link(destination: destination) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.accent(scheme)).widgetAccentable()
                    Text("\(count)").font(.system(size: options.compact ? 17 : 20, weight: .bold)).monospacedDigit()
                }
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, options.compact ? 5 : 7)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: Continue watching hero

    @ViewBuilder private var hero: some View {
        if let item = watching.first {
            Link(destination: item.url ?? WidgetLink.section(.home).url) {
                HStack(spacing: 10) {
                    WidgetThumb(item: item, images: entry.images, symbol: "film", radius: 6)
                        .frame(height: options.compact ? 52 : 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(strings.text("Continue Watching"))
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                        Text(item.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        let detail = [item.subtitle, item.caption].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                        if !detail.isEmpty {
                            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let progress = item.progress {
                            WidgetProgressBar(value: progress).padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(options.compact ? 8 : 10)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    // MARK: Rows

    private func rowHeader(_ title: String, symbol: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.accent(scheme)).widgetAccentable()
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private func upNextRow(limit: Int) -> some View {
        if !upNext.isEmpty {
            VStack(alignment: .leading, spacing: options.compact ? 4 : 6) {
                rowHeader(strings.text("My Shows"), symbol: "calendar", destination: WidgetLink.upNext(profile: nil).url)
                ForEach(Array(upNext.prefix(limit))) { item in
                    Link(destination: item.url ?? WidgetLink.upNext(profile: nil).url) {
                        HStack(spacing: 8) {
                            WidgetThumb(item: item, images: entry.images, symbol: "tv", radius: 4)
                                .frame(height: options.compact ? 28 : 34)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                if let subtitle = item.subtitle {
                                    Text(subtitle).font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(palette.accent(scheme)).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func liveRow(limit: Int) -> some View {
        if !channels.isEmpty {
            VStack(alignment: .leading, spacing: options.compact ? 4 : 6) {
                rowHeader(strings.text("Live TV"), symbol: "antenna.radiowaves.left.and.right",
                          destination: WidgetLink.section(.live).url)
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(channels.prefix(limit))) { item in
                        Link(destination: item.url ?? WidgetLink.section(.live).url) {
                            VStack(alignment: .leading, spacing: 3) {
                                WidgetThumb(item: item, images: entry.images, symbol: "antenna.radiowaves.left.and.right",
                                            ratio: 16.0 / 10.0, radius: 6, fit: true)
                                Text(item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    @ViewBuilder private func readingRow(limit: Int) -> some View {
        if !reading.isEmpty {
            VStack(alignment: .leading, spacing: options.compact ? 4 : 6) {
                rowHeader(strings.text("Continue Reading"), symbol: "book.pages.fill",
                          destination: WidgetLink.section(.novels).url)
                HStack(alignment: .top, spacing: 10) {
                    ForEach(Array(reading.prefix(limit))) { item in
                        Link(destination: item.url ?? WidgetLink.section(.novels).url) {
                            HStack(spacing: 7) {
                                WidgetThumb(item: item, images: entry.images, symbol: "book.closed", radius: 4)
                                    .frame(height: options.compact ? 38 : 46)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                    if let subtitle = item.subtitle {
                                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    if let progress = item.progress {
                                        WidgetProgressBar(value: progress, height: 3)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}
#endif
