#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// Every "continue" list (Continue Watching, the two Continue Reading widgets, My Shows, Airing Today) in the medium,
/// large and extra large sizes, in the one design the app's Continue Watching row has: picture cards with the progress
/// ring in the corner, the latest as a big card. Videos are landscape; comic and book covers and show posters are
/// portrait, so their big card puts the cover beside the words, over the cover blurred.
/// Large: the big card with a row of cards under it. Medium: a row of cards. Extra large: the big card and a grid beside it.
struct WidgetCards: View {
    let items: [WidgetItem]
    let images: WidgetImageSet
    let family: WidgetFamily
    let symbol: String
    let fallback: URL
    /// Covers and posters (2:3) rather than video frames.
    var portrait = false
    /// My Shows and Airing Today: the day or time is the news, so it leads, in the highlight.
    var highlightsSubtitle = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    /// Cards in a row: landscape cards are wider.
    private var columns: Int { portrait ? 4 : 2 }

    var body: some View {
        switch family {
        case .systemMedium:
            HStack(alignment: .top, spacing: portrait ? 10 : 12) {
                ForEach(0..<columns, id: \.self) { card($0, fills: true, detail: portrait) }
            }
        case .systemExtraLarge:
            HStack(spacing: 14) {
                if let first = items.first { hero(first) }
                VStack(spacing: 12) {
                    let across = portrait ? 3 : 2
                    ForEach(0..<2, id: \.self) { line in
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(0..<across, id: \.self) { card(1 + line * across + $0, fills: true, detail: true) }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        default:
            VStack(spacing: 12) {
                if let first = items.first { hero(first) }
                if items.count > 1 {
                    HStack(alignment: .top, spacing: portrait ? 10 : 12) {
                        ForEach(0..<columns, id: \.self) { card(1 + $0, fills: false, detail: true) }
                    }
                }
            }
        }
    }

    private func hero(_ item: WidgetItem) -> some View {
        WidgetHeroCard(item: item, images: images, symbol: symbol, fallback: fallback, portrait: portrait, highlightsSubtitle: highlightsSubtitle)
    }

    // MARK: Cards

    /// A smaller card: the picture with the ring in its corner, the name under it (and the episode or day, where there's
    /// room). `fills`: the picture takes the height the card is given; otherwise it keeps the picture's shape.
    @ViewBuilder private func card(_ index: Int, fills: Bool, detail showsDetail: Bool) -> some View {
        if let item = items.widgetElement(index) {
            Link(destination: item.url ?? fallback) {
                VStack(alignment: .leading, spacing: 4) {
                    Group {
                        if fills { WidgetPicture(item: item, images: images, symbol: symbol) } else { WidgetPicture(item: item, images: images, symbol: symbol).aspectRatio(portrait ? 2.0 / 3.0 : 16.0 / 9.0, contentMode: .fit) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: portrait ? 8 : 10, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if let progress = item.progress { WidgetProgressBadge(value: progress).padding(4) }
                    }
                    if highlightsSubtitle, let day = item.subtitle {
                        Text(day).font(.system(size: 11, weight: .bold)).foregroundStyle(palette.accent(scheme)).lineLimit(1)
                    }
                    Text(item.title).font(.system(size: portrait ? 11 : 12, weight: .semibold)).lineLimit(1)
                    if showsDetail, !highlightsSubtitle, let detail = item.detail(dayApart: highlightsSubtitle) {
                        Text(detail).font(.system(size: portrait ? 10 : 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .top)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: fills ? .infinity : 1)
        }
    }
}

/// The latest thing as a big card: a video's frame with the words over its foot, or a cover beside them.
struct WidgetHeroCard: View {
    let item: WidgetItem
    let images: WidgetImageSet
    let symbol: String
    let fallback: URL
    var portrait = false
    var highlightsSubtitle = false
    /// Half a medium widget: the ring goes to the top corner, so the words have the whole width.
    var narrow = false
    @Environment(\.widgetPalette) private var palette

    var body: some View {
        Link(destination: item.url ?? fallback) {
            if portrait { portraitHero } else { landscapeHero }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A video's frame across the card, the name and episode over its foot, the ring in the corner.
    private var landscapeHero: some View {
        WidgetPicture(item: item, images: images, symbol: symbol)
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.8), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 8) {
                    words(titleLines: 2)
                    Spacer(minLength: 4)
                    if !narrow, let progress = item.progress { WidgetProgressBadge(value: progress) }
                }
                .foregroundStyle(.white)
                .padding(narrow ? 10 : 12)
            }
            .overlay(alignment: .topTrailing) {
                if narrow, let progress = item.progress { WidgetProgressBadge(value: progress).padding(8) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// A cover beside the name and chapter, over the cover blurred; the ring under the words.
    private var portraitHero: some View {
        HStack(alignment: .center, spacing: 12) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { WidgetArtwork(image: images[item.image], title: item.title, symbol: symbol) }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 8) {
                words(titleLines: 3)
                if let progress = item.progress { WidgetProgressBadge(value: progress) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color(red: 0.1, green: 0.1, blue: 0.14)
                if let image = images[item.image] {
                    Image(decorative: image, scale: 1).resizable().widgetPicture().aspectRatio(contentMode: .fill).blur(radius: 30).opacity(0.75)
                }
                Color.black.opacity(0.35)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// The big card's words: the day first for My Shows, then the name, then the episode or chapter.
    private func words(titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if highlightsSubtitle, let day = item.subtitle {
                Text(day).font(.system(size: 12, weight: .bold)).foregroundStyle(palette.accent(.dark)).lineLimit(1)
            }
            Text(item.title).font(.system(size: 16, weight: .bold)).lineLimit(titleLines)
            if let detail = item.detail(dayApart: highlightsSubtitle) {
                Text(detail).font(.system(size: 12, weight: .medium)).opacity(0.8).lineLimit(1)
            }
        }
    }
}

/// The picture filling whatever frame it is given, never sizing it.
struct WidgetPicture: View {
    let item: WidgetItem
    let images: WidgetImageSet
    let symbol: String

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { WidgetArtwork(image: images[item.image], title: item.title, symbol: symbol) }
            .clipped()
    }
}

extension WidgetItem {
    /// The episode or chapter with its count ("Vol. 01 · 1/240"); for My Shows (`dayApart`) the episode, the day being shown apart.
    func detail(dayApart: Bool) -> String? {
        let parts = (dayApart ? [caption] : [subtitle, caption]).compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// How far through, as the app's Continue Watching shows it: a small ring and the percentage on a dark capsule.
struct WidgetProgressBadge: View {
    let value: Double

    var body: some View {
        let value = min(max(value, 0), 1)
        HStack(spacing: 3) {
            ZStack {
                Circle().stroke(.white.opacity(0.3), lineWidth: 2)
                Circle().trim(from: 0, to: max(value, 0.03))
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 10, height: 10)
            Text(value.formatted(.percent.precision(.fractionLength(0))))
                .font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6).frame(height: 18)
        .background(Capsule().fill(.black.opacity(0.55)))
    }
}
#endif
