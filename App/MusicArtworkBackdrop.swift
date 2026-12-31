#if os(iOS)
import SwiftUI
import TVCore

/// Now Playing's backdrop, as Music draws it (#3664): the cover itself, blurred far past recognition, in two layers that
/// turn slowly against each other while the song plays, over the cover's average colour, dimmed toward the controls so
/// white text stays clear. A new song's cover fades in over the last. Still under Reduce Motion.
struct MusicArtworkBackdrop: View {
    let url: URL?
    let tint: Color
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The cover, shrunk and blurred once: Core Animation only turns it (`TurningCover`).
    @State private var thumbnail: (url: URL, image: CGImage)?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(colors: [tint.blend(with: .black, by: 0.15), tint.blend(with: .black, by: 0.6)], startPoint: .top, endPoint: .bottom)
                if let thumbnail {
                    TurningCover(image: thumbnail.image, spread: Self.spread, turns: playing && !reduceMotion)
                        .id(thumbnail.url)
                        .transition(.opacity)
                }
                // Darker toward the foot, where the controls are, and a little overall so a light cover keeps white text clear.
                // A step darker than it was (#10587): the lyrics over a pale cover read weakly against it.
                LinearGradient(stops: [.init(color: .black.opacity(0.18), location: 0), .init(color: .black.opacity(0.3), location: 0.45),
                                       .init(color: .black.opacity(0.58), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .animation(.easeInOut(duration: 0.9), value: thumbnail?.url)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: url) {
            guard let url, thumbnail?.url != url else { return }
            guard let image = await PosterPalette.image(url), !Task.isCancelled else { return }
            let cover = Cover(image)
            let small = await Task.detached(priority: .utility) { Self.blurred(cover.image).map(Cover.init) }.value
            guard !Task.isCancelled, let small else { return }
            thumbnail = (url, small.image)
        }
    }

    /// A cover handed to and from the shrinking task: a CGImage is immutable.
    private final class Cover: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    /// The cover's side in pixels, and the margin around it the blur spreads into.
    nonisolated private static let side = 96, margin = 18
    nonisolated private static let spread = CGFloat(side + margin * 2) / CGFloat(side)

    /// The cover small, its colours a little stronger, blurred by 6% of its side, clear around the edge. All of it on the
    /// CPU: never a Metal context, which the system stops an app for using in the background, where the song can change (#2531).
    nonisolated private static func blurred(_ image: CGImage) -> CGImage? {
        let full = side + margin * 2, space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: full, height: full, bitsPerComponent: 8, bytesPerRow: full * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: margin, y: margin, width: side, height: side))
        // A little stronger than it was (#10587), so the backdrop's colour stands against the lyrics.
        let saturation: Float = 1.5
        for index in stride(from: 0, to: full * full * 4, by: 4) where pixels[index + 3] > 0 {
            let red = Float(pixels[index]), green = Float(pixels[index + 1]), blue = Float(pixels[index + 2])
            let grey = red * 0.213 + green * 0.715 + blue * 0.072, alpha = Float(pixels[index + 3])
            for (offset, value) in [red, green, blue].enumerated() {
                pixels[index + offset] = UInt8(min(alpha, max(0, grey + (value - grey) * saturation)))
            }
        }
        guard let vivid = context.makeImage() else { return nil }
        return DiscoverPainter.blurred(vivid, sigma: 0.06 * Double(side) / Double(full), space: space)
    }
}
#endif
