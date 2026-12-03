#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// Continue Watching in the medium, large and extra large sizes: landscape cards with the progress ring in the corner,
/// as the app's own Continue Watching row has them, rather than a list of small posters and thin bars.
/// Large: the latest as a big card with two under it. Medium: two cards. Extra large: the big card and four beside it.
struct WidgetWatchingCards: View {
    let items: [WidgetItem]
    let images: WidgetImageSet
    let family: WidgetFamily
    let symbol: String
    let fallback: URL

    var body: some View {
        switch family {
        case .systemMedium:
            HStack(spacing: 12) {
                card(0, fills: true, detail: false)
                card(1, fills: true, detail: false)
            }
        case .systemExtraLarge:
            HStack(spacing: 14) {
                if let first = items.first { hero(first) }
                VStack(spacing: 12) {
                    HStack(spacing: 12) { card(1, fills: true, detail: true); card(2, fills: true, detail: true) }
                    HStack(spacing: 12) { card(3, fills: true, detail: true); card(4, fills: true, detail: true) }
                }
                .frame(maxWidth: .infinity)
            }
        default:
            VStack(spacing: 12) {
                if let first = items.first { hero(first) }
                if items.count > 1 {
                    HStack(alignment: .top, spacing: 12) { card(1, fills: false, detail: true); card(2, fills: false, detail: true) }
                }
            }
        }
    }

    /// The latest: its picture across the card, the name and episode over the foot, the ring in the corner.
    private func hero(_ item: WidgetItem) -> some View {
        Link(destination: item.url ?? fallback) {
            artwork(item)
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.8), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(alignment: .bottom, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 16, weight: .bold)).lineLimit(2)
                            if let detail = detail(item) {
                                Text(detail).font(.system(size: 12, weight: .medium)).opacity(0.8).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        if let progress = item.progress { WidgetProgressBadge(value: progress) }
                    }
                    .foregroundStyle(.white)
                    .padding(12)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A smaller card: the picture with the ring in its corner, the name under it (and the episode, where there's room).
    /// `fills`: the picture takes the height the card is given; otherwise it is 16:9 of the card's width.
    @ViewBuilder private func card(_ index: Int, fills: Bool, detail showsDetail: Bool) -> some View {
        if let item = items.widgetElement(index) {
            Link(destination: item.url ?? fallback) {
                VStack(alignment: .leading, spacing: 4) {
                    Group {
                        if fills { artwork(item) } else { artwork(item).aspectRatio(16.0 / 9.0, contentMode: .fit) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if let progress = item.progress { WidgetProgressBadge(value: progress).padding(5) }
                    }
                    Text(item.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if showsDetail, let detail = detail(item) {
                        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .top)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: fills ? .infinity : 1)
        }
    }

    /// The picture filling whatever frame it is given, never sizing it.
    private func artwork(_ item: WidgetItem) -> some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { WidgetArtwork(image: images[item.image], title: item.title, symbol: symbol) }
            .clipped()
    }

    /// The episode, or the source when there's no episode name.
    private func detail(_ item: WidgetItem) -> String? {
        [item.subtitle, item.caption].compactMap { $0 }.first { !$0.isEmpty }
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
