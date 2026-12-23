import SwiftUI
import TVCore

/// One media badge (4K, Dolby Vision, Atmos) as the Apple TV app and Infuse draw them: the word in a thin rounded
/// outline, in the color of the text around it, so it reads on a plain row, the accent-filled episode playing and a
/// focused tvOS chip alike. On a picture (a poster, an episode's still) it sits on a dark plate of its own instead.
struct MediaBadgeLabel: View {
    let text: String
    /// The word's point size; the outline and its padding follow it.
    let size: CGFloat
    var onPicture = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
        let label = Text(verbatim: text)
            .font(.system(size: size, weight: .bold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, size * 0.4).padding(.vertical, size * 0.12)
        if onPicture {
            label.foregroundStyle(.white)
                .background(.black.opacity(0.55), in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.5) }
        } else {
            label.overlay { shape.strokeBorder(.foreground.opacity(0.6), lineWidth: size > 14 ? 1.5 : 1) }
        }
    }
}

/// A name's badges on one line, never wrapped and never cut: a tight row first uses the short words (DV for Dolby
/// Vision), then drops badges from the end, the least wanted first (`MediaTags.badges`).
struct MediaBadgeRow: View {
    let badges: [MediaBadge]
    let size: CGFloat
    var onPicture = false
    var limit = Int.max
    /// Read as the row is drawn, as `EpisodeFileDetail` reads the master switch: badges worked out before a kind
    /// was turned off in Settings give it up at once, not at the next launch.
    @StoredSetting(MediaBadgeSetting.hiddenKey) private var hiddenKinds = ""
    /// A custom badge pack's address (Settings › Media Badges); empty draws the built-in words.
    @StoredSetting(MediaBadgeSetting.packKey) private var packAddress = ""
    /// The pack's picture for each shown badge's word, once matched; a badge with none keeps its word.
    @State private var pictures: [String: URL] = [:]
    var body: some View {
        let shown = Array(MediaBadgeSetting.shown(badges, hidden: MediaBadgeSetting.hidden(hiddenKinds)).prefix(limit))
        if !shown.isEmpty {
            ViewThatFits(in: .horizontal) {
                ForEach(Self.variants(shown), id: \.self) { words in
                    HStack(spacing: size * 0.4) {
                        ForEach(words, id: \.self) { word in
                            if let picture = pictures[word] {
                                AsyncImage(url: picture) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFit().frame(height: size * 1.9)
                                    } else {
                                        MediaBadgeLabel(text: word, size: size, onPicture: onPicture)
                                    }
                                }
                            } else {
                                MediaBadgeLabel(text: word, size: size, onPicture: onPicture)
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shown.map(\.text).joined(separator: ", "))
            .task(id: packAddress + "\n" + shown.map(\.text).joined(separator: ".")) { await matchPack(shown) }
        }
    }

    /// Each badge's word matched against the custom pack on its own ("4K", "Dolby Vision"), so the kinds,
    /// their order and the viewer's switches stay the built-in ones and only the drawing changes. Pictures
    /// must be HTTPS; a pack that can't be read, or a word it doesn't know, leaves the built-in word.
    private func matchPack(_ shown: [MediaBadge]) async {
        guard let url = MediaBadgeSetting.packURL(packAddress) else { pictures = [:]; return }
        var found: [String: URL] = [:]
        for badge in shown {
            if let picture = await BadgePacks.shared.badges(url, for: badge.text)?.first?.image,
               picture.scheme == "https" {
                found[badge.text] = picture
                if badge.short != badge.text { found[badge.short] = picture }
            }
        }
        if !Task.isCancelled { pictures = found }
    }

    /// Every badge in full, then with the short words, then one badge fewer each time, and at last none: the row then
    /// takes no room of its own, so a narrow episode row keeps its title on one line ("Episode / 1" on Apple TV).
    static func variants(_ badges: [MediaBadge]) -> [[String]] {
        var result: [[String]] = []
        for count in stride(from: badges.count, through: 1, by: -1) {
            for words in [badges.prefix(count).map(\.text), badges.prefix(count).map(\.short)] where !result.contains(words) {
                result.append(words)
            }
        }
        return result + [[]]
    }
}

/// The small line under an episode: its badges and size ("[4K] [DV] 5.2G") with Media Badges on, else the text line
/// ("4K · 5.2G", #620).
struct EpisodeFileDetail: View {
    let detail: EpisodeFileInfo.Detail
    /// Read as the line is drawn, not when the episode list was worked out: a list made before the setting was
    /// turned off kept its badges on the player's episodes until the app was started again (#6043).
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    @StoredSetting(MediaBadgeSetting.hiddenKey) private var hiddenKinds = ""
    #if os(iOS)
    @ScaledMetric(relativeTo: .caption2) private var badgeSize: CGFloat = 9
    #else
    private let badgeSize = MediaBadgeMetrics.episode
    #endif
    var body: some View {
        let visible = MediaBadgeSetting.shown(detail.badges, hidden: MediaBadgeSetting.hidden(hiddenKinds))
        if !showsMediaBadges || visible.isEmpty {
            // A name that was only media words ("2160p") has no text line of its own: with the badges off it says
            // nothing, rather than leaving a gap the height of a caption.
            if let text = detail.text {
                Text(text).font(.caption2).monospacedDigit().lineLimit(1).opacity(0.6)
            }
        } else {
            HStack(spacing: badgeSize * 0.45) {
                MediaBadgeRow(badges: visible, size: badgeSize, limit: MediaBadgeMetrics.episodeLimit).opacity(0.8)
                if let size = detail.size {
                    Text(size).font(.caption2).monospacedDigit().lineLimit(1).fixedSize().opacity(0.6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((visible.map(\.text) + [detail.size].compactMap { $0 }).joined(separator: " · "))
        }
    }
}

extension MediaBadgeSetting {
    /// The badges are read from names: a name that says nothing gets none, which the note says so no one looks for a fault.
    static var note: String {
        L10n.text("Shows badges such as 4K, Dolby Vision and Dolby Atmos on episodes, files and video pages when their names or the source's notes mention them.")
    }
}

enum MediaBadgeMetrics {
    /// An episode shows its resolution, range and sound at most: with every badge, rows of a grid kept different
    /// numbers of them as their sizes (5G, 5.2G) left a little more or less room.
    static let episodeLimit = 3
    #if os(tvOS)
    static let episode: CGFloat = 17, header: CGFloat = 20, poster: CGFloat = 18, row: CGFloat = 17
    #elseif os(macOS)
    static let episode: CGFloat = 8.5, header: CGFloat = 10.5, poster: CGFloat = 9, row: CGFloat = 9
    #else
    static let episode: CGFloat = 9, header: CGFloat = 11, poster: CGFloat = 9.5, row: CGFloat = 10
    #endif
}
