#if !os(tvOS)
import SwiftUI

/// Adding a book to the shelf (#4629): its cover lifts off the page, travels to the shelf button and lands in it, and the
/// button takes the weight. One picture moves, by transforms alone, and nothing runs once it has landed. With Reduce
/// Motion the button only changes.
struct ShelfFlight: ViewModifier {
    enum Place: Hashable { case book, mark }
    struct Places: PreferenceKey {
        static let defaultValue: [Place: Anchor<CGRect>] = [:]
        static func reduce(value: inout [Place: Anchor<CGRect>], nextValue: () -> [Place: Anchor<CGRect>]) { value.merge(nextValue()) { $1 } }
    }

    let cover: CGImage?
    /// Which flight this is; nil while none is under way.
    let flight: Int?
    let landed: () -> Void

    func body(content: Content) -> some View {
        // On the page's own content, so both places keep still while it scrolls.
        content.overlayPreferenceValue(Places.self) { places in
            if let flight {
                GeometryReader { page in
                    if let cover, let book = places[.book], let mark = places[.mark] {
                        FlyingCover(cover: cover, from: page[book], to: page[mark], landed: landed).id(flight)
                    } else {
                        // No cover yet, or a layout that draws the book elsewhere: only the landing.
                        Color.clear.onAppear(perform: landed)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// Where the cover leaves from, or where it lands.
    func shelfPlace(_ place: ShelfFlight.Place) -> some View {
        anchorPreference(key: ShelfFlight.Places.self, value: .bounds) { [place: $0] }
    }
}

private struct FlyingCover: View {
    let cover: CGImage
    let from: CGRect
    let to: CGRect
    let landed: () -> Void
    @State private var flies = false

    private struct Pose { var x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1, tilt = 0.0, turn = 0.0, shade = 1.0 }
    private static let time = 0.62

    var body: some View {
        let away = CGSize(width: to.midX - from.midX, height: to.midY - from.midY), end = max(20 / max(from.width, 1), 0.05)
        let lean = away.width < 0 ? -1.0 : 1.0
        Image(decorative: cover, scale: 1).resizable().scaledToFill()
            .frame(width: from.width, height: from.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            // The shadow is a plain shape's, so the picture needs no pass of its own before the first frame.
            .background { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black).shadow(color: .black.opacity(0.35), radius: 14, y: 8) }
            .keyframeAnimator(initialValue: Pose(), trigger: flies) { content, pose in
                content.scaleEffect(pose.scale)
                    .rotation3DEffect(.degrees(pose.turn), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                    .rotationEffect(.degrees(pose.tilt))
                    .offset(x: pose.x, y: pose.y)
                    .opacity(pose.shade)
            } keyframes: { _ in
                // It rises toward the viewer first, then falls into the button.
                KeyframeTrack(\.scale) { CubicKeyframe(1.06, duration: 0.14); CubicKeyframe(end, duration: 0.48) }
                KeyframeTrack(\.y) { CubicKeyframe(-min(from.height * 0.14, 34), duration: 0.18); CubicKeyframe(away.height, duration: 0.44) }
                KeyframeTrack(\.x) { CubicKeyframe(-away.width * 0.03, duration: 0.16); CubicKeyframe(away.width, duration: 0.46) }
                KeyframeTrack(\.tilt) { CubicKeyframe(-4 * lean, duration: 0.16); CubicKeyframe(14 * lean, duration: 0.3); CubicKeyframe(0, duration: 0.16) }
                KeyframeTrack(\.turn) { CubicKeyframe(0, duration: 0.14); CubicKeyframe(-32 * lean, duration: 0.3); CubicKeyframe(0, duration: 0.18) }
                KeyframeTrack(\.shade) { LinearKeyframe(1, duration: 0.55); LinearKeyframe(0, duration: 0.07) }
            }
            .position(x: from.midX, y: from.midY)
            .task {
                flies = true
                try? await Task.sleep(for: .seconds(Self.time - 0.05))
                if !Task.isCancelled { landed() }
            }
    }
}

/// The shelf button taking a book: it gives under it and springs back, with a ring and sparks in the cover's colours.
struct ShelfLanding: ViewModifier {
    /// How many books have landed.
    let landings: Int
    let colors: [Color]
    @State private var progress: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Give { var x: CGFloat = 1, y: CGFloat = 1 }

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: Give(), trigger: reduceMotion ? 0 : landings) { view, give in
                view.scaleEffect(x: give.x, y: give.y, anchor: .bottom)
            } keyframes: { _ in
                KeyframeTrack(\.y) { CubicKeyframe(0.72, duration: 0.08); SpringKeyframe(1.16, duration: 0.16, spring: .snappy); SpringKeyframe(1, duration: 0.36, spring: .bouncy) }
                KeyframeTrack(\.x) { CubicKeyframe(1.2, duration: 0.08); SpringKeyframe(0.94, duration: 0.16, spring: .snappy); SpringKeyframe(1, duration: 0.36, spring: .bouncy) }
            }
            .overlay {
                if progress < 1 { Sparks(progress: progress, colors: colors).frame(width: 110, height: 110).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .onChange(of: landings) {
                guard !reduceMotion else { return }
                progress = 0
                withAnimation(.timingCurve(0.12, 0.7, 0.2, 1, duration: 0.6)) { progress = 1 }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: landings)
    }
}

/// Drawn in one pass, so a dozen sparks cost as much as one view.
private struct Sparks: View, Animatable {
    var progress: CGFloat
    let colors: [Color]
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2), fade = 1 - progress * progress
            let ring = 14 + 24 * progress
            context.stroke(Path(ellipseIn: CGRect(x: center.x - ring, y: center.y - ring, width: ring * 2, height: ring * 2)),
                           with: .color((colors.first ?? .accentColor).opacity(0.55 * fade)), lineWidth: 3 * (1 - progress) + 0.3)
            for index in 0..<12 {
                let far = index.isMultiple(of: 2), angle = Double(index) * .pi / 6 + 0.2
                let reach = 12 + (far ? 38 : 26) * progress, length = (far ? 9.0 : 6.0) * fade + 0.5
                let way = CGVector(dx: cos(angle), dy: sin(angle)), fall = 7 * progress * progress
                var spark = Path()
                spark.move(to: CGPoint(x: center.x + way.dx * reach, y: center.y + way.dy * reach + fall))
                spark.addLine(to: CGPoint(x: center.x + way.dx * (reach + length), y: center.y + way.dy * (reach + length) + fall))
                context.stroke(spark, with: .color((colors.isEmpty ? .accentColor : colors[index % colors.count]).opacity(fade)), style: StrokeStyle(lineWidth: far ? 2.6 : 2, lineCap: .round))
            }
        }
    }
}
#endif
