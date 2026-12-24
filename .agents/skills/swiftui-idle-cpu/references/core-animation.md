# Moving a SwiftUI decoration to layers

The pattern: a representable wraps one platform view, the view owns a few `CALayer`s, and each layer gets an endless
animation once. After that the app does no work per frame.

## Base view

Works for iOS, tvOS and macOS. Subclasses override `arrange`.

```swift
#if os(macOS)
typealias LayerMotionPlatformView = NSView
#else
typealias LayerMotionPlatformView = UIView
#endif

class LayerMotionView: LayerMotionPlatformView {
    /// The layers' parent, y down on every platform; the view's own layer belongs to the system.
    let stage = CALayer()
    private var arranged: CGSize?

    init() {
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        stage.isGeometryFlipped = true
        layer?.addSublayer(stage)
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(stage)
        #endif
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Places the layers and starts them.
    func arrange(_ size: CGSize) {}

    final func rearrange() {
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        arranged = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.frame = bounds
        arrange(bounds.size)
        CATransaction.commit()
    }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); if arranged != bounds.size { rearrange() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); rearrange() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); if arranged != bounds.size { rearrange() } }
    override func didMoveToWindow() { super.didMoveToWindow(); rearrange() }
    #endif

    static func endless(_ keyPath: String, from: Any, to: Any, duration: TimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }
}
```

## Example: a shimmer

```swift
final class Band: LayerMotionView {
    private static let period = 1.35
    private let gradient = CAGradientLayer()
    override init() {
        super.init()
        gradient.colors = [0, 0.2, 0].map { CGColor(gray: 1, alpha: $0) }
        gradient.startPoint = CGPoint(x: 0, y: 0.5); gradient.endPoint = CGPoint(x: 1, y: 0.5)
        stage.masksToBounds = true
        stage.addSublayer(gradient)
    }
    override func arrange(_ size: CGSize) {
        let width = size.width * 0.6
        gradient.frame = CGRect(x: -width, y: 0, width: width, height: size.height)
        let sweep = Self.endless("position.x", from: -width / 2, to: size.width + width / 2, duration: Self.period)
        // In step with every other placeholder, whenever it appeared.
        sweep.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: Self.period)
        gradient.add(sweep, forKey: "sweep")
    }
}
```

## Traps

**Motion that stops**
- A layer that leaves its window loses its animations. Add them again in `didMoveToWindow`, not only at creation.
- Going to the background removes them too, unless `isRemovedOnCompletion` is false.
- Add each animation under a fixed key, so arranging again replaces it instead of stacking a second one.

**Pause and resume**
- To pause, read `now = layer.convertTime(CACurrentMediaTime(), from: nil)`, then set `speed = 0` and `timeOffset = now`.
- To resume, keep `held = timeOffset`, set `speed = 1`, `timeOffset = 0`, `beginTime = 0`, then
  `beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - held`. Any other order makes the picture jump.
- An animation added while the clock stands still needs an explicit small `beginTime` (0.001). The default means "the
  moment it was added", which on a stopped clock may never come.

**Unwanted motion**
- Setting a layer's frame, contents or opacity animates by itself. Wrap placement in a transaction with actions disabled.
- SwiftUI calls `updateUIView` often. Keep the last inputs in an `Equatable` value and return early when they match, or
  every update restarts the motion.

**Colour and size**
- Layers don't follow dark mode or tint. Resolve in the representable with `color.resolve(in: context.environment)` and
  make the resolved colours part of the `Equatable` inputs.
- Give views with a natural size a `sizeThatFits`, or they take all the space offered and the row changes height.
- Rasterize at the screen's scale. A picture drawn at 1x looks soft only on the device.
- A focus colour that SwiftUI used to fade will switch at once. Animate it or mention it.

**Platform**
- On the Mac put layers in your own child layer with `isGeometryFlipped`, and return nil from `hitTest`. On iOS turn off user
  interaction. Otherwise the decoration swallows clicks.
- Reduce Motion: place the layers and skip the animation. Match what the old view did.

**Cost that only moved**
- The render server still draws. Avoid live blur filters, masks and shadows without a path on moving layers: blur once into
  an image, then move the image.
- Many small stacks on a scrolling page should stop turning while out of sight or in a covered window.

## Copying a system effect

Measure it, don't guess: record the original at 60 fps, crop to the icon, and read each part's brightness over time to get
the period, the delay between parts, the rise, the fall and the dim level. For a symbol, draw it once and show parts of the
same image with `contentsRect`. Cut in the real gaps between the parts, found from the image's alpha; equal slices cut
through a bar at some sizes and weights.
