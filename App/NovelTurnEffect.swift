import SwiftUI
import TVCore

/// The shape that lets the next page show through an effect turn. Cover grows a rectangle in from the side the
/// page arrives from; ripple and ink grow a circle from the touch, with a wave or a soft edge. The turn's
/// progress is the shape's animatable data, so SwiftUI interpolates the mask on the mode's own curve.
struct NovelTurnMaskShape: Shape {
    var style: NovelTurnStyle
    var progress: Double
    var forward: Bool
    var origin: CGPoint?
    var size: CGSize
    var timing: NovelTurnTiming

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(1, max(0, progress))
        if p <= 0 { return Path() }
        switch style {
        case .cover:
            // The next page comes over the current one, which stays where it is.
            let width = rect.width * p
            let x = forward ? rect.maxX - width : rect.minX
            return Path(CGRect(x: x, y: rect.minY, width: width, height: rect.height))
        case .ripple, .ink:
            let center = origin ?? CGPoint(x: rect.midX, y: rect.midY)
            let diagonal = hypot(rect.width, rect.height)
            let radius = diagonal * timing.spread * p
            if radius <= 0 { return Path() }
            let count = 96
            var path = Path()
            for i in 0...count {
                let angle = Double(i) / Double(count) * 2 * .pi
                let wobble: Double
                if style == .ripple {
                    // Three waves travelling out with the circle, as in the reference recording.
                    wobble = 0.045 * sin(angle * Double(max(1, timing.waves)) + p * 2 * .pi)
                } else {
                    // Ink bleeds unevenly: a slow, low-frequency edge.
                    wobble = 0.07 * sin(angle * 3 + p * 1.4) + 0.04 * sin(angle * 7 - p * 2.1)
                }
                let r = radius * (1 + wobble)
                let point = CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            return path
        case .slide, .curl, .instant:
            return Path(rect)
        }
    }
}

/// The mask's view: black where the new page is visible, transparent where the current one still is. Ink's
/// edge is blurred so the bleed has no hard line; the blur eases away as the page finishes arriving.
struct NovelTurnReveal: ViewModifier, Animatable {
    var style: NovelTurnStyle
    var progress: Double
    var forward: Bool
    var origin: CGPoint?
    var size: CGSize
    var timing: NovelTurnTiming

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.mask {
            NovelTurnMaskShape(style: style, progress: progress, forward: forward,
                               origin: origin, size: size, timing: timing)
                .fill(Color.black)
                .blur(radius: style == .ink ? timing.inkBlur * (1 - min(1, max(0, progress))) : 0)
        }
    }
}

/// The rings that spread out over a ripple turn, in step with the revealing circle. Purely decorative:
/// the view never takes a touch, so the reader's swipe and tap zones stay exactly as they were.
struct NovelRippleRings: View, Animatable {
    /// Animated with the circle: without it the rings jumped to their end and were gone.
    var progress: Double
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    let origin: CGPoint?
    let size: CGSize
    let timing: NovelTurnTiming

    var body: some View {
        let center = origin ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let diagonal = hypot(size.width, size.height)
        let waves = max(1, timing.waves)
        ZStack(alignment: .topLeading) {
            ForEach(0..<waves, id: \.self) { index in
                let phase = min(1, max(0, progress - Double(index) * 0.12))
                let diameter = diagonal * timing.spread * phase * 2
                Circle()
                    .stroke(Color.primary.opacity(progress > 0 && progress < 1 ? 0.16 * (1 - phase) : 0), lineWidth: 1.5)
                    .frame(width: diameter, height: diameter)
                    .position(center)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}
