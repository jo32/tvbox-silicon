#if os(iOS)
import SwiftUI
import TVCore
import UIKit

// The iPhone and iPad player's timelines in UIKit: the seek bar and the slim bar a slide across the picture shows.
// Core Animation moves the handle between the clock's four readings a second, so nothing runs per frame while a video
// plays. In SwiftUI the whole bar, its glass time label included, was built again for each of those frames.

/// Observes a `PlayerClock` for a UIKit view: `changed` runs once per turn of the main loop after anything `read` changed.
@MainActor private final class ClockWatch {
    private var generation = 0

    func start(_ read: @escaping @MainActor () -> Void, changed: @escaping @MainActor () -> Void) {
        generation += 1
        track(generation, read, changed)
    }
    func stop() { generation += 1 }

    private func track(_ current: Int, _ read: @escaping @MainActor () -> Void, _ changed: @escaping @MainActor () -> Void) {
        withObservationTracking { read() } onChange: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                self.track(current, read, changed)
                changed()
            }
        }
    }
}

/// The track: what is loaded, what has played, the intro and outro marks, and the handle.
private final class TimelineTrack: UIView {
    private let rail = UIView(), played = UIView(), knob = UIView()
    private let loaded = CAShapeLayer()
    private var dots: [UIView] = []
    private let thickness: (idle: CGFloat, held: CGFloat), knobSize: (idle: CGFloat, held: CGFloat)
    private(set) var held = false
    private var fraction: CGFloat = 0
    private var ranges: [Range<Double>] = [], marks: [Double] = [], duration = 0.0

    init(thickness: (CGFloat, CGFloat), knob size: (CGFloat, CGFloat), rail opacity: CGFloat) {
        self.thickness = thickness
        knobSize = size
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        rail.backgroundColor = .white.withAlphaComponent(opacity)
        rail.clipsToBounds = true
        loaded.fillColor = UIColor.white.withAlphaComponent(0.65).cgColor
        rail.layer.addSublayer(loaded)
        played.backgroundColor = .white
        rail.addSubview(played)
        knob.backgroundColor = .white
        knob.layer.shadowColor = UIColor.black.cgColor
        knob.layer.shadowOpacity = 0.35
        knob.layer.shadowRadius = 3
        knob.layer.shadowOffset = .zero
        // Drawn at its largest and scaled down, so growing under the finger is a transform.
        knob.bounds = CGRect(x: 0, y: 0, width: size.1, height: size.1)
        knob.layer.cornerRadius = size.1 / 2
        knob.layer.shadowPath = UIBezierPath(ovalIn: knob.bounds).cgPath
        addSubview(rail)
        addSubview(knob)
        applyHeld()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyHeld()
        // A new width (the phone turned): the handle's place on it at once, not gliding there (#6350).
        place()
        drawLoaded()
        placeMarks()
    }

    /// Moves to `fraction` of the length, over `glide` seconds.
    func move(to fraction: CGFloat, glide: Double) {
        self.fraction = min(1, max(0, fraction))
        guard glide > 0, window != nil else {
            played.layer.removeAllAnimations()
            knob.layer.removeAnimation(forKey: "position")
            return place()
        }
        UIView.animate(withDuration: glide, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) { self.place() }
    }

    /// How many points `fraction` is from where the handle was last sent.
    func distance(to fraction: CGFloat) -> CGFloat { abs(min(1, max(0, fraction)) - self.fraction) * bounds.width }

    func setHeld(_ held: Bool) {
        guard held != self.held else { return }
        self.held = held
        UIView.animate(springDuration: 0.3, bounce: 0.3, options: [.beginFromCurrentState, .allowUserInteraction]) { self.applyHeld() }
    }

    func setLoaded(_ ranges: [Range<Double>], marks: [Double], duration: Double) {
        let resized = duration != self.duration
        if resized || ranges != self.ranges { self.ranges = ranges; self.duration = duration; drawLoaded() }
        if resized || marks != self.marks { self.marks = marks; placeMarks() }
    }

    private func applyHeld() {
        let height = held ? thickness.held : thickness.idle
        rail.frame = CGRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
        rail.layer.cornerRadius = height / 2
        played.frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: height)
        let scale = held ? 1 : knobSize.idle / knobSize.held
        knob.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    private func place() {
        let x = bounds.width * fraction
        played.frame = CGRect(x: 0, y: 0, width: x, height: rail.bounds.height)
        knob.center = CGPoint(x: x, y: bounds.height / 2)
    }

    private func drawLoaded() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // As tall as the held rail, which clips it.
        let area = CGRect(x: 0, y: 0, width: bounds.width, height: thickness.held)
        loaded.frame = area
        loaded.path = BufferedTrack(ranges: ranges, duration: duration).path(in: area).cgPath
        CATransaction.commit()
    }

    private func placeMarks() {
        dots.forEach { $0.removeFromSuperview() }
        dots = marks.compactMap { mark in
            guard duration > 0, bounds.width > 0, mark > 0, mark < duration else { return nil }
            let size = ProgressBarMark.size, dot = UIView()
            dot.frame = CGRect(x: bounds.width * mark / duration - size / 2, y: (bounds.height - size) / 2, width: size, height: size)
            dot.layer.cornerRadius = size / 2
            dot.backgroundColor = .black.withAlphaComponent(0.55)
            dot.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
            dot.layer.borderWidth = 1.5
            insertSubview(dot, belowSubview: knob)
            return dot
        }
    }
}

/// The time in its capsule: glass, or with Classic controls none (`backed`: a dark plate, over the bare picture).
private final class TimeCapsule: UIView {
    private let label = UILabel()
    private let backed: Bool, inset: CGSize, style: UIFont.TextStyle, weight: UIFont.Weight, dimmed: CGFloat
    private var surface: UIVisualEffectView?
    private var classic: Bool?
    private var parts: [String] = []

    init(style: UIFont.TextStyle, weight: UIFont.Weight, inset: CGSize, backed: Bool, dimmed: CGFloat) {
        self.style = style; self.weight = weight; self.inset = inset; self.backed = backed; self.dimmed = dimmed
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        overrideUserInterfaceStyle = .dark
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
        setFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TimeCapsule, _) in view.setFont(); view.write() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setFont() {
        let size = UIFont.preferredFont(forTextStyle: style, compatibleWith: traitCollection).pointSize
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    func setClassic(_ classic: Bool) {
        guard classic != self.classic else { return }
        self.classic = classic
        surface?.removeFromSuperview(); surface = nil
        backgroundColor = classic && backed ? .black.withAlphaComponent(0.55) : .clear
        label.layer.shadowOpacity = classic && !backed ? 0.55 : 0
        label.layer.shadowRadius = 3
        label.layer.shadowOffset = CGSize(width: 0, height: 1)
        guard !classic else { return }
        let effect: UIVisualEffect
        if #available(iOS 26, *), LiquidGlassSupport.current { effect = UIGlassEffect(style: .regular) } else { effect = UIBlurEffect(style: .systemUltraThinMaterialDark) }
        let view = UIVisualEffectView(effect: effect)
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        insertSubview(view, at: 0)
        surface = view
        setNeedsLayout()
    }

    /// The first part white, the others dimmer. True when the text changed, and with it maybe the size.
    @discardableResult func show(_ parts: [String]) -> Bool {
        guard parts != self.parts else { return false }
        self.parts = parts
        write()
        return true
    }

    private func write() {
        let text = NSMutableAttributedString(string: parts.first ?? "", attributes: [.foregroundColor: UIColor.white])
        for part in parts.dropFirst() {
            text.append(NSAttributedString(string: "  " + part, attributes: [.foregroundColor: UIColor.white.withAlphaComponent(dimmed)]))
        }
        label.attributedText = text
        superview?.setNeedsLayout()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: ceil(text.width) + inset.width * 2, height: ceil(text.height) + inset.height * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: inset.width, dy: inset.height)
        layer.cornerRadius = bounds.height / 2
        if #available(iOS 26, *) { surface?.cornerConfiguration = .capsule() } else {
            surface?.layer.cornerRadius = bounds.height / 2
            surface?.clipsToBounds = true
        }
    }
}

/// The frame from the place the handle is held at.
private final class ScrubFrame: UIView {
    private let picture = UIImageView()
    private(set) var image: CGImage?

    init(corner: CGFloat) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        alpha = 0
        picture.clipsToBounds = true
        picture.layer.cornerRadius = corner
        picture.layer.borderColor = UIColor.white.withAlphaComponent(0.8).cgColor
        picture.layer.borderWidth = 1
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(picture)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.4
        layer.shadowRadius = 6
        layer.shadowOffset = .zero
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows `image`, or fades out. The last frame stays in place while it fades.
    func show(_ image: CGImage?) {
        let appears = image != nil
        if let image, image !== self.image { picture.image = UIImage(cgImage: image) }
        if appears != (self.image != nil) {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.alpha = appears ? 1 : 0 }
        }
        self.image = image
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: picture.layer.cornerRadius).cgPath
    }
}

// MARK: Seek bar

/// The seek bar with the time over its start and, in SwiftUI, the episode buttons over its end.
struct PlayerSeekBar<Accessory: View>: View {
    static var height: CGFloat { SeekBar<EmptyView>.height }
    let clock: PlayerClock
    /// The controls show: hidden, the bar follows nothing.
    let visible: Bool
    let playing: Bool
    let hold: (Bool) -> Void
    let sought: () -> Void
    var marks: [Double] = []
    var skipMarks: [Double] = []
    var sliding = false
    var slideStart: Double?
    var previewLength: CGFloat = 160
    @ViewBuilder let accessory: () -> Accessory
    @State private var dragging = false
    @Environment(\.classicPlayerControls) private var classic

    var body: some View {
        SeekBarHost(clock: clock, state: SeekBarView.State(visible: visible, playing: playing, marks: marks, skipMarks: skipMarks, sliding: sliding,
                                                           slideStart: slideStart, previewLength: previewLength, classic: classic),
                    hold: { dragging = $0; hold($0) }, sought: sought)
            .frame(height: Self.height)
            // Gone while scrubbing, when the time grows with the scrubbing speed's label and the finger is there to scrub.
            .overlay(alignment: .topTrailing) {
                if !dragging && !sliding { accessory().frame(height: SeekBar<EmptyView>.timeRow).transition(.opacity) }
            }
            .animation(.easeOut(duration: 0.15), value: !dragging && !sliding)
    }
}

private struct SeekBarHost: UIViewRepresentable {
    let clock: PlayerClock
    let state: SeekBarView.State
    let hold: (Bool) -> Void
    let sought: () -> Void

    func makeUIView(context: Context) -> SeekBarView { SeekBarView(clock: clock) }
    func updateUIView(_ view: SeekBarView, context: Context) {
        view.hold = hold
        view.sought = sought
        view.apply(state)
    }
    static func dismantleUIView(_ view: SeekBarView, coordinator: ()) { view.stop() }
}

final class SeekBarView: UIView {
    struct State: Equatable {
        var visible = false, playing = false
        var marks: [Double] = [], skipMarks: [Double] = []
        var sliding = false
        var slideStart: Double?
        var previewLength: CGFloat = 160
        var classic = false
    }
    private static let timeRow = SeekBar<EmptyView>.timeRow, gap: CGFloat = 6, barRow: CGFloat = 32

    var hold: (Bool) -> Void = { _ in }
    var sought: () -> Void = {}
    private let clock: PlayerClock
    private let watch = ClockWatch()
    private let track = TimelineTrack(thickness: (4, 6), knob: (14, 24), rail: 0.25)
    private let time = TimeCapsule(style: .footnote, weight: .medium, inset: CGSize(width: 10, height: 5), backed: false, dimmed: 0.75)
    private let frameView = ScrubFrame(corner: 8)
    private var state = State()
    private var watching = false
    private var shownPosition = 0.0
    /// Where a drag began: the position then and the finger's start. The handle moves by as much as the finger does.
    private var drag: (position: Double, location: CGPoint)?
    private var touched = CGPoint.zero
    /// Slower scrubbing while the finger moves away from the bar: half, a quarter and a tenth of the speed.
    private var fineness = 1.0
    private let selection = UISelectionFeedbackGenerator(), grip = UIImpactFeedbackGenerator(style: .soft)

    init(clock: PlayerClock) {
        self.clock = clock
        super.init(frame: .zero)
        backgroundColor = .clear
        for view in [time, track, frameView] as [UIView] { addSubview(view) }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        addGestureRecognizer(press)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = L10n.text("Playback Position")
        accessibilityIdentifier = "player.seek"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(_ next: State) {
        guard next != state || !watching else { return }
        let appearing = next.visible && !state.visible
        state = next
        time.setClassic(next.classic)
        updateWatch()
        refresh(glides: !appearing)
    }

    func stop() {
        watching = false
        watch.stop()
        // Taken away mid-drag (the next episode began): the video goes to where the finger was, as when it lifts.
        if drag != nil { finish(tapped: false) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateWatch()
        if window != nil { refresh(glides: false) }
    }

    private var held: Bool { drag != nil || state.sliding }

    /// Follows the clock only while there is something to see.
    private func updateWatch() {
        let wanted = window != nil && (state.visible || held)
        guard wanted != watching else { return }
        watching = wanted
        guard wanted else { return watch.stop() }
        let clock = clock
        watch.start { _ = (clock.position, clock.duration, clock.scrubbing, clock.bufferedRanges, clock.preview) }
            changed: { [weak self] in self?.refresh(glides: true) }
    }

    private func refresh(glides: Bool) {
        guard window != nil else { return }
        let duration = clock.duration
        let raw = clock.scrubbing ?? (glides ? clock.position : clock.currentPosition)
        let value = min(max(0, raw), max(0, duration))
        track.setLoaded(clock.bufferedRanges, marks: state.skipMarks, duration: duration)
        track.setHeld(held)
        let fraction = duration > 0 ? value / duration : 0
        // From one reading of the clock to the next in one linear move; a seek, a drag or a step too small to see at once.
        let glide = glides && state.playing && !held && clock.scrubbing == nil && value > shownPosition && value - shownPosition < 2.5
        track.move(to: fraction, glide: glide && track.distance(to: fraction) > 0.2 ? 0.27 : 0)
        shownPosition = value
        var parts = [SeekBar<EmptyView>.format(value) + " / " + SeekBar<EmptyView>.format(duration)]
        if state.sliding, let start = state.slideStart { parts.append(Self.moved(value - start)) }
        if let speed = SeekBar<EmptyView>.fineLabel(fineness) { parts.append(speed) }
        time.show(parts)
        frameView.show(held ? clock.preview : nil)
        if held { setNeedsLayout() }
    }

    static func moved(_ seconds: Double) -> String { (seconds < 0 ? "\u{2212}" : "+") + SeekBar<EmptyView>.format(abs(seconds)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = time.sizeThatFits(bounds.size)
        time.frame = CGRect(x: 0, y: (Self.timeRow - size.height) / 2, width: size.width, height: size.height)
        track.frame = CGRect(x: 0, y: Self.timeRow + Self.gap, width: bounds.width, height: Self.barRow)
        // The frame at the finger, above the time, centred on the handle and kept on screen.
        if let image = frameView.image {
            let size = SeekBar<EmptyView>.previewSize(width: image.width, height: image.height, length: state.previewLength)
            let x = clock.duration > 0 ? bounds.width * shownPosition / clock.duration : 0
            frameView.frame = CGRect(x: min(max(0, x - size.width / 2), max(0, bounds.width - size.width)), y: -size.height - 8, width: size.width, height: size.height)
        }
    }

    /// Only the bar's own row takes touches: the buttons sit over the row above it.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { track.frame.contains(point) }

    // MARK: Dragging

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        let location = press.location(in: self)
        switch press.state {
        case .began: begin(at: location)
        case .changed: follow(location)
        case .ended:
            guard let start = drag else { return }
            finish(tapped: hypot(location.x - touched.x, location.y - touched.y) < 6 && start.location == touched)
        case .cancelled, .failed: finish(tapped: false)
        default: break
        }
    }

    private func begin(at location: CGPoint) {
        guard clock.duration > 0, bounds.width > 0 else { return }
        // From where the video is, wherever the finger lands; a tap that doesn't slide jumps (`finish`).
        let value = min(max(0, clock.scrubbing ?? clock.currentPosition), clock.duration)
        drag = (value, location)
        touched = location
        fineness = 1
        grip.impactOccurred(intensity: 0.6)
        selection.prepare()
        hold(true)
        updateWatch()
        clock.scrub(to: value, secondsPerPoint: clock.duration / bounds.width)
        refresh(glides: false)
    }

    private func follow(_ location: CGPoint) {
        guard let begin = drag else { return }
        let duration = clock.duration
        guard duration > 0, bounds.width > 0 else { return }
        let away = abs(location.y - touched.y)
        let wanted = away > 150 ? 0.1 : away > 100 ? 0.25 : away > 50 ? 0.5 : 1
        if wanted != fineness {
            // Carry on from here at the new speed, so the handle doesn't jump.
            fineness = wanted
            drag = (clock.scrubbing ?? begin.position, location)
            selection.selectionChanged()
            return refresh(glides: false)
        }
        let old = clock.scrubbing ?? begin.position
        let target = min(max(0, begin.position + (location.x - begin.location.x) / bounds.width * duration * fineness), duration)
        guard target != old else { return }
        if ScrubPreview.ticks(from: old, to: target, marks: state.marks, duration: duration) { selection.selectionChanged() }
        clock.scrub(to: target, secondsPerPoint: duration / bounds.width * fineness)
        refresh(glides: false)
    }

    private func finish(tapped: Bool) {
        guard drag != nil else { return }
        if tapped, bounds.width > 0, clock.duration > 0 {
            clock.scrub(to: clock.duration * min(max(0, touched.x / bounds.width), 1), secondsPerPoint: clock.duration / bounds.width)
        }
        drag = nil
        fineness = 1
        hold(false)
        clock.endScrub()
        sought()
        updateWatch()
        refresh(glides: false)
    }

    // MARK: VoiceOver

    override var accessibilityValue: String? {
        get { SeekBar<EmptyView>.format(clock.scrubbing ?? clock.currentPosition) }
        set {}
    }
    override func accessibilityIncrement() { step(1) }
    override func accessibilityDecrement() { step(-1) }
    private func step(_ direction: Double) {
        let step = SkipInterval.current()
        clock.seek(to: min(max(0, (clock.scrubbing ?? clock.currentPosition) + direction * step), clock.duration), tolerance: SeekTolerance.skip(step))
        sought()
    }
}

// MARK: Slide across the picture

/// A slide across the picture with the controls hidden (#4272, #4269): a slim bar along the bottom and, above its
/// handle and kept inside the picture, the frame there (Settings › Playback › Scrub Preview Thumbnails) and the time in
/// a small capsule. Smaller in a watch page's player (#4280). It reads the clock itself: the player's own view did, for
/// the value VoiceOver says, and so the whole player was built again at each step of the finger.
struct SlideScrubBar: UIViewRepresentable {
    /// The longer side of the frame in a watch page's player; the full-screen one is the seek bar's 160.
    static let compactPreview: CGFloat = 112
    let clock: PlayerClock
    /// Where the slide began.
    let start: Double
    var marks: [Double] = []
    /// In a watch page's player.
    let compact: Bool

    func makeUIView(context: Context) -> SlideScrubView { SlideScrubView(clock: clock, compact: compact) }
    func updateUIView(_ view: SlideScrubView, context: Context) {
        view.apply(start: start, marks: marks, classic: context.environment.classicPlayerControls)
    }
    static func dismantleUIView(_ view: SlideScrubView, coordinator: ()) { view.stop() }
}

final class SlideScrubView: UIView {
    private let clock: PlayerClock, compact: Bool
    private let watch = ClockWatch()
    private let track = TimelineTrack(thickness: (3, 3), knob: (10, 10), rail: 0.3)
    private let time: TimeCapsule
    private let frameView: ScrubFrame
    private var start = 0.0, target = 0.0, marks: [Double] = []

    init(clock: PlayerClock, compact: Bool) {
        self.clock = clock
        self.compact = compact
        time = TimeCapsule(style: compact ? .caption1 : .footnote, weight: .semibold,
                           inset: compact ? CGSize(width: 8, height: 3) : CGSize(width: 10, height: 5), backed: true, dimmed: 0.7)
        frameView = ScrubFrame(corner: compact ? 6 : 8)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for view in [track, time, frameView] as [UIView] { addSubview(view) }
        isAccessibilityElement = true
        accessibilityIdentifier = "player.swipeSeek"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(start: Double, marks: [Double], classic: Bool) {
        self.start = start
        self.marks = marks
        time.setClassic(classic)
        refresh()
    }

    func stop() { watch.stop() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return watch.stop() }
        let clock = clock
        watch.start { _ = (clock.duration, clock.scrubbing, clock.preview) } changed: { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        // Fading out after the finger lifted, the bar stays where it was let go.
        let duration = clock.duration
        if let scrubbing = clock.scrubbing { target = min(max(0, scrubbing), duration) } else if target == 0 { target = min(max(0, start), duration) }
        track.setLoaded([], marks: marks, duration: duration)
        track.move(to: duration > 0 ? target / duration : 0, glide: 0)
        time.show([SeekBar<EmptyView>.format(target) + " / " + SeekBar<EmptyView>.format(duration), SeekBarView.moved(target - start)])
        frameView.show(clock.preview)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let row: CGFloat = 10
        track.frame = CGRect(x: 0, y: bounds.height - row, width: bounds.width, height: row)
        let x = clock.duration > 0 ? bounds.width * target / clock.duration : 0
        let label = time.sizeThatFits(bounds.size)
        let picture = frameView.image.map {
            SeekBar<EmptyView>.previewSize(width: $0.width, height: $0.height, length: compact ? Self.compactLength : 160)
        } ?? .zero
        // The frame and the time move as one, centred on the handle and kept inside the picture.
        let bubble = max(label.width, picture.width)
        let left = min(max(0, x - bubble / 2), max(0, bounds.width - bubble))
        let top = bounds.height - row - (compact ? 6 : 10) - label.height
        time.frame = CGRect(x: left + (bubble - label.width) / 2, y: top, width: label.width, height: label.height)
        if frameView.image != nil {
            frameView.frame = CGRect(x: left + (bubble - picture.width) / 2, y: top - (compact ? 4 : 6) - picture.height, width: picture.width, height: picture.height)
        }
    }
    private static let compactLength = SlideScrubBar.compactPreview

    override var accessibilityValue: String? {
        get { "\(Int(clock.scrubbing ?? start))" }
        set {}
    }
}
#endif
