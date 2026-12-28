import SwiftUI
import TVCore

// What the Bangumi and Trakt pages in Settings are made of: who is signed in, their numbers, and shelves of covers.

/// The account's picture, or the first letter of its name until there is one.
struct WatchAccountAvatar: View {
    let url: URL?
    let name: String
    let tint: Color
    var size: CGFloat = 92

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else {
                tint.overlay { Text(name.prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .semibold, design: .rounded)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// A row of totals; a dash for one that isn't known (yet).
struct WatchAccountNumbers: View {
    let items: [(label: String, value: Int?)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.label) { item in
                VStack(spacing: 3) {
                    Text(item.value.map { $0.formatted() } ?? "–").monospacedDigit().contentTransition(.numericText())
                        .lineLimit(1).minimumScaleFactor(0.6)
                        #if os(tvOS)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        #else
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        #endif
                    Text(item.label).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

#if !os(tvOS)
/// The numbers on their card.
struct WatchAccountCard: View {
    let items: [(label: String, value: Int?)]
    var body: some View {
        WatchAccountNumbers(items: items).padding(.vertical, 18).padding(.horizontal, 6)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 20)
    }
}

/// Covers in a row that scrolls sideways.
struct WatchAccountShelf<Items: RandomAccessCollection, Card: View>: View where Items.Element: Identifiable {
    let title: String
    let items: Items
    @ViewBuilder let card: (Items.Element) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { ForEach(items) { card($0) } }.padding(.horizontal, 20)
            }
            .scrollIndicators(.never)
            // Covers fade out at the edges instead of being cut.
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                }
            }
        }
    }
}

struct WatchAccountCover: View {
    let cover: URL?
    let title: String
    let detail: String
    static let width: CGFloat = 104

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            PosterImage(url: cover)
                .frame(width: Self.width, height: 146).background(.primary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title).font(.footnote.weight(.semibold)).lineLimit(1).padding(.top, 5)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: Self.width, alignment: .leading).contentShape(Rectangle())
    }
}

struct WatchAccountSignOut: View {
    let action: () -> Void
    var body: some View {
        Button(role: .destructive, action: action) {
            Text(L10n.text("Sign Out")).font(.body.weight(.medium)).foregroundStyle(.red).padding(.horizontal, 26).frame(height: 42)
                .background(.primary.opacity(0.06), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
#endif
