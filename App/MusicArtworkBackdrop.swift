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
    /// The timeline stops while the app is off screen (`ScenePhase.hidesApp`).
    @Environment(\.scenePhase) private var scenePhase
    /// The cover, shrunk to a few dozen pixels: blurred and stretched, it looks the same, and costs far less to draw.
    @State private var thumbnail: (url: URL, image: CGImage)?
    /// One turn of the layers, in seconds.
    private static let period: Double = 80

    var body: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height) * 1.25
            ZStack {
                LinearGradient(colors: [tint.blend(with: .black, by: 0.15), tint.blend(with: .black, by: 0.6)], startPoint: .top, endPoint: .bottom)
                if let thumbnail {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !playing || scenePhase.hidesApp)) { timeline in
                        let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period * 360
                        ZStack {
                            layer(thumbnail.image, side: side)
                                .rotationEffect(.degrees(reduceMotion ? 0 : turn))
                                .offset(x: -side * 0.18, y: -side * 0.22)
                            layer(thumbnail.image, side: side * 0.85)
                                .rotationEffect(.degrees(180 - (reduceMotion ? 0 : turn * 1.3)))
                                .offset(x: side * 0.22, y: side * 0.24)
                                .opacity(0.85)
                        }
                    }
                    .id(thumbnail.url)
                    .transition(.opacity)
                }
                // Darker toward the foot, where the controls are, and a little overall so a light cover keeps white text clear.
                LinearGradient(stops: [.init(color: .black.opacity(0.12), location: 0), .init(color: .black.opacity(0.22), location: 0.45),
                                       .init(color: .black.opacity(0.5), location: 1)], startPoint: .top, endPoint: .bottom)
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
            let small = await Task.detached(priority: .utility) { Self.shrink(cover.image).map(Cover.init) }.value
            guard !Task.isCancelled, let small else { return }
            thumbnail = (url, small.image)
        }
    }

    private func layer(_ image: CGImage, side: CGFloat) -> some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.medium)
            .saturation(1.35)
            .frame(width: side, height: side)
            .blur(radius: side * 0.06, opaque: false)
    }

    /// A cover handed to and from the shrinking task: a CGImage is immutable.
    private final class Cover: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    /// The cover drawn at 48 × 48 with Core Graphics, on the CPU: never a Metal context, which the system stops an app
    /// for using in the background, where the song can change (#2531).
    nonisolated private static func shrink(_ image: CGImage) -> CGImage? {
        let side = 48
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }
}
#endif
