import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: The holiday's own look
// A holiday can bring its own look in the feed (`scene`, `titleImage`, `colors`): a clip looping behind the whole page,
// an animation of ornaments over its top (HEVC with alpha, so the page shows around them), the greeting as artwork and
// the page's colours. Each file is downloaded once into Caches (FestivalAssetCache). A clip's poster stands in until it
// plays, with Reduce Motion, and on Watch Now's card. Whatever the feed leaves out is the style's drawn scene
// (FestivalAtmosphere.swift).

extension Color {
    /// A feed colour (`#RRGGBB` or `#RRGGBBAA`), or nil.
    init?(festival hex: String?) {
        guard let hex, let value = FestivalFeed.Colors.rgba(hex) else { return nil }
        self.init(red: value.red, green: value.green, blue: value.blue, opacity: value.alpha)
    }
}

extension FestivalFeed.Festival {
    /// Which weather drifts over the page: the scene's, else the style's; nil for none.
    var weatherStyle: FestivalFeed.Style? {
        switch scene?.weather {
        case "snow": .christmas
        case "glitter": .newYear
        case "embers": .springFestival
        case "none": nil
        default: style
        }
    }

    /// The page has its own background, so the style's drawn scene stays away.
    var hasOwnBackground: Bool { scene?.background != nil }
}

/// A picture from the feed (a poster, the greeting's artwork), with its transparency. Clear until it's in.
struct FestivalImage: View {
    let url: URL?
    var contentMode: ContentMode = .fit
    @State private var image: Image?

    var body: some View {
        ZStack {
            if let image {
                image.resizable().aspectRatio(contentMode: contentMode)
            } else {
                Color.clear
            }
        }
        .task(id: url) { image = await Self.load(url) }
    }

    private static func load(_ url: URL?) async -> Image? {
        guard let url, let file = await FestivalAssetCache.shared.file(for: url) else { return nil }
        guard let data = await Task.detached(priority: .utility, operation: { try? Data(contentsOf: file) }).value else { return nil }
        #if os(macOS)
        return NSImage(data: data).map { Image(nsImage: $0) }
        #else
        return UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }
}

/// One of the holiday's clips looping muted, its poster until it plays. It plays while `playing` (on screen, the app in
/// front) and isn't loaded at all without `animates` (Reduce Motion), which keeps the poster.
struct FestivalLoop: View {
    let media: FestivalFeed.Media
    let playing: Bool
    let animates: Bool
    @State private var player = FestivalClipPlayer()

    var body: some View {
        let video = animates ? media.video : nil
        ZStack {
            if !player.ready { FestivalImage(url: media.poster, contentMode: .fill) }
            if video != nil {
                FestivalVideoLayer(player: player.player)
                    .opacity(player.ready ? 1 : 0)
                    .animation(.easeOut(duration: 0.4), value: player.ready)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: video) { await player.load(video) }
        .onChange(of: playing, initial: true) { _, playing in player.setActive(playing) }
        .onDisappear { player.stop() }
    }
}

/// Behind the Holidays page, filling the screen: the holiday's background clip under a veil of its colour that deepens
/// as the rows scroll up over it; or its colour; or the style's colour theme.
struct FestivalBackground: View {
    let festival: FestivalFeed.Festival
    let scroll: FestivalScroll
    let playing: Bool
    let animates: Bool

    var body: some View {
        let color = Color(festival: festival.colors?.background)
        GeometryReader { proxy in
            ZStack {
                if let media = festival.scene?.background(upright: proxy.size.height > proxy.size.width) {
                    color ?? .black
                    FestivalLoop(media: media, playing: playing, animates: animates)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                    FestivalVeil(color: color ?? .black, scroll: scroll, heroHeight: DiscoverLayout.heroHeight(proxy.size.width))
                } else if let color {
                    color
                } else {
                    ThemeCanvas(palette: ColorTheme(festival.style).palette, dark: true)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The veil over the background clip: light over the hero, deeper toward the foot where the rows are, and deeper still as
/// they scroll up. Reads the scroll on its own, so scrolling doesn't evaluate the page again.
private struct FestivalVeil: View {
    let color: Color
    let scroll: FestivalScroll
    let heroHeight: CGFloat

    var body: some View {
        let share = heroHeight > 0 ? min(1, max(0, scroll.y) / heroHeight) : 0
        LinearGradient(colors: [color.opacity(0.05 + 0.45 * share), color.opacity(0.4 + 0.3 * share)], startPoint: .top, endPoint: .bottom)
    }
}

/// The holiday's animation over the top of its page, as wide as the page at the clip's own shape (no taller than the hero).
struct FestivalOverlay: View {
    let media: FestivalFeed.Media
    let width: CGFloat
    let maxHeight: CGFloat
    let playing: Bool
    let animates: Bool

    var body: some View {
        let height = min(maxHeight, width / CGFloat(media.aspect ?? 4))
        FestivalLoop(media: media, playing: playing, animates: animates)
            .frame(width: width, height: height)
            .clipped()
    }
}

/// The greeting: the feed's artwork for it; or its text, in the feed's colour and glow, or in metal.
struct FestivalTitle: View {
    let festival: FestivalFeed.Festival
    /// A clip's own title, in place of the holiday's greeting.
    var text: String?
    let size: CGFloat
    let light: Double
    var alignment: Alignment = .center

    var body: some View {
        if text == nil, let art = festival.titleImage, let url = art.address() {
            let aspect = CGFloat(art.aspect ?? 3)
            let height = size * 2.2
            FestivalImage(url: url)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: height * aspect, maxHeight: height, alignment: alignment)
                .accessibilityElement()
                .accessibilityLabel(festival.title.text())
                .accessibilityAddTraits(.isHeader)
        } else if let color = Color(festival: festival.colors?.title) {
            let glow = Color(festival: festival.colors?.titleGlow) ?? color
            Text(text ?? festival.title.text())
                .font(.system(size: size, weight: .heavy, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(color)
                .shadow(color: .black.opacity(0.55), radius: 0.5, y: 1.2)
                .shadow(color: glow.opacity(0.5), radius: size * 0.35)
        } else {
            FestivalMetalText(text: text ?? festival.title.text(), size: size, style: festival.style, light: light)
        }
    }
}
