#if os(iOS)
import SwiftUI
import TVCore
import UIKit

// The iPhone and iPad player's timelines in UIKit: the seek bar and the slim bar a slide across the picture shows.
// Core Animation moves the handle between the clock's four readings a second, so nothing runs per frame while a video
// plays. In SwiftUI the whole bar, its glass time label included, was built again for each of those frames.

/// Observes a `PlayerClock` for a UIKit view: `changed` runs once per turn of the main loop after anything `read` changed.
@MainActor final class ClockWatch {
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
    private var thickness: (idle: CGFloat, held: CGFloat), knobSize: (idle: CGFloat, held: CGFloat)
    private let standard: (thickness: (CGFloat, CGFloat), knob: (CGFloat, CGFloat), rail: CGFloat)
    private(set) var held = false
    private var fraction: CGFloat = 0
    private var ranges: [Range<Double>] = [], marks: [Double] = [], duration = 0.0

    init(thickness: (CGFloat, CGFloat), knob size: (CGFloat, CGFloat), rail opacity: CGFloat) {
        self.thickness = thickness
        knobSize = size
        standard = (thickness, size, opacity)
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
        shapeKnob()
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

    /// Drawn at its largest and scaled down, so growing under the finger is a transform.
    private func shapeKnob() {
        knob.bounds = CGRect(x: 0, y: 0, width: knobSize.held, height: knobSize.held)
        knob.layer.cornerRadius = knobSize.held / 2
        knob.layer.shadowPath = UIBezierPath(ovalIn: knob.bounds).cgPath
    }

    /// As a player layout wants it; nil is as it always is. A knob of 0 shows only while the bar is held.
    func restyle(tint: UIColor?, rail color: UIColor?, thickness line: CGFloat?, knob size: CGFloat?) {
        played.backgroundColor = tint ?? .white; knob.backgroundColor = tint ?? .white
        rail.backgroundColor = color ?? .white.withAlphaComponent(standard.rail)
        let line = line.map { min(24, max(1, $0)) }, size = size.map { min(32, max(0, $0)) }
        let thick = line.map { ($0, $0 * standard.thickness.1 / standard.thickness.0) } ?? standard.thickness
        let round = size.map { ($0, $0 == 0 ? standard.knob.1 : $0 * standard.knob.1 / standard.knob.0) } ?? standard.knob
        guard thick != thickness || round != knobSize else { return }
        thickness = thick; knobSize = round
        // At once: under a scale the bounds are the held size's.
        knob.transform = .identity
        shapeKnob()
        setNeedsLayout()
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
        let scale = held ? 1 : max(0.01, knobSize.idle / knobSize.held)
        knob.transform = CGAffineTransform(scaleX: scale, y: scale)
        knob.alpha = held || knobSize.idle > 0 ? 1 : 0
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
    private var surface: UIView?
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
        let size = own.map { UIFontMetrics(forTextStyle: style).scaledValue(for: $0.size, compatibleWith: traitCollection) }
            ?? UIFont.preferredFont(forTextStyle: style, compatibleWith: traitCollection).pointSize
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: own?.weight ?? weight)
    }

    /// How much larger the capsule is drawn while the seek bar is held, to about a title's size whatever its own.
    var enlarged: CGFloat { max(1, min(1.5, 24 / max(1, label.font.pointSize))) }
    /// Its text is drawn for the larger size, so that growing doesn't blur it.
    func sharpen(for scale: CGFloat) { label.contentScaleFactor = max(1, traitCollection.displayScale) * scale }

    // What a player layout asks for: another type, no glass.
    private var own: (size: CGFloat, weight: UIFont.Weight)?, plain = false, asked = false
    func restyle(font: (size: CGFloat, weight: UIFont.Weight)?, plain: Bool) {
        if font?.size != own?.size || font?.weight != own?.weight { own = font; setFont(); write() }
        if plain != self.plain { self.plain = plain; setClassic(asked) }
    }

    func setClassic(_ wanted: Bool) {
        asked = wanted
        let classic = wanted || plain
        guard classic != self.classic else { return }
        self.classic = classic
        surface?.removeFromSuperview(); surface = nil
        backgroundColor = classic && backed ? .black.withAlphaComponent(0.55) : .clear
        label.layer.shadowOpacity = classic && !backed ? 0.55 : 0
        label.layer.shadowRadius = 3
        label.layer.shadowOffset = CGSize(width: 0, height: 1)
        guard !classic else { return }
        let view = playerGlass()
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
        // The digits are all as wide: most seconds the capsule keeps its size.
        if sizeThatFits(.zero) != bounds.size { superview?.setNeedsLayout() }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: ceil(text.width) + inset.width * 2, height: ceil(text.height) + inset.height * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: inset.width, dy: inset.height)
        layer.cornerRadius = bounds.height / 2
        if #unavailable(iOS 26) { surface?.layer.cornerRadius = bounds.height / 2 }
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

/// The seek bar with the time over its start; the buttons over its end are the controls' own (`PlayerControlsController`).
final class SeekBarView: UIView {
    struct State: Equatable {
        var visible = false, playing = false
        var marks: [Double] = [], skipMarks: [Double] = []
        var sliding = false
        var slideStart: Double?
        var previewLength: CGFloat = 160
        var classic = false
        /// The time played and the time left stand at the bar's ends (`TimeBesideBar`).
        var timeBeside = false
        /// The wall-clock time the video ends at stands with the time (`FinishTime`).
        var showsFinish = false
        /// The speed playing, so the finish time is when it really ends; 1 while unknown.
        var rate: Double = 1
    }
    private static let timeRow = SeekBar<EmptyView>.timeRow, gap: CGFloat = 6
    /// The bar's own row, all there is of it where the time stands beside it and the buttons have their own row.
    static let barRow: CGFloat = 32

    var hold: (Bool) -> Void = { _ in }
    var sought: () -> Void = {}
    private let clock: PlayerClock
    private let watch = ClockWatch()
    private let track = TimelineTrack(thickness: (4, 6), knob: (14, 24), rail: 0.25)
    private let time = TimeCapsule(style: .footnote, weight: .medium, inset: CGSize(width: 10, height: 5), backed: false, dimmed: 0.75)
    /// At the bar's ends, with `State.timeBeside`: played, and left.
    private let played = TimeCapsule(style: .footnote, weight: .medium, inset: CGSize(width: 8, height: 5), backed: false, dimmed: 0.75)
    private let left = TimeCapsule(style: .footnote, weight: .medium, inset: CGSize(width: 8, height: 5), backed: false, dimmed: 0.75)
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
        for view in [time, played, left, track, frameView] as [UIView] { addSubview(view) }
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
        if next.timeBeside != state.timeBeside { setNeedsLayout() }
        state = next
        for view in [time, played, left] { view.setClassic(next.classic) }
        updateWatch()
        refresh(glides: !appearing)
    }

    func stop() {
        watching = false
        watch.stop()
        guard drag != nil else { return }
        drag = nil
        fineness = 1
        clock.cancelScrub()
        hold(false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateWatch()
        if window != nil { refresh(glides: false) }
    }

    private var held: Bool { drag != nil || state.sliding }
    private var shownHeld = false

    /// Held, the time is what the finger is aiming at, too small to read in the corner (#11532): it grows and rides above
    /// the handle, under the frame there, and goes back to its corner on release. Moved and scaled, never laid out again.
    private func placeTime() {
        let size = time.sizeThatFits(bounds.size), scale = shownHeld ? time.enlarged : 1
        let middle = bounds.height - Self.barRow - Self.gap - Self.timeRow / 2, half = size.width * scale / 2
        let handle = track.frame.minX + (clock.duration > 0 ? track.frame.width * shownPosition / clock.duration : 0)
        time.bounds.size = size
        time.center = CGPoint(x: shownHeld ? min(max(half, handle), max(half, bounds.width - half)) : half, y: middle)
        time.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    private func updateHeld() {
        guard held != shownHeld else { return }
        layoutIfNeeded()
        shownHeld = held
        if shownHeld { time.sharpen(for: time.enlarged) }
        // Its text may have changed with the hold: that size first, so only the move is animated.
        time.bounds.size = time.sizeThatFits(bounds.size)
        time.layoutIfNeeded()
        guard !UIAccessibility.isReduceMotionEnabled else { return placeTime() }
        UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) { self.placeTime() }
    }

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
        // From one reading of the clock to the next in one linear move; a seek, a drag or a step under one pixel at once.
        let glide = glides && state.playing && !held && clock.scrubbing == nil && value > shownPosition && value - shownPosition < 2.5
        track.move(to: fraction, glide: glide && track.distance(to: fraction) > 1 / max(1, traitCollection.displayScale) ? 0.27 : 0)
        shownPosition = value
        // When it ends, at the speed playing: the rest of the video from now (#11824). While
        // scrubbing, from where the finger is aiming, so the finish follows the drag.
        let finish = state.showsFinish && duration > 0
            ? "\u{2192} " + Date.now.addingTimeInterval(max(0, duration - value) / max(state.rate, 0.01))
                .formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale))
            : nil
        var parts = [SeekBar<EmptyView>.format(value) + " / " + SeekBar<EmptyView>.format(duration)]
        if let finish { parts.append(finish) }
        if state.sliding, let start = state.slideStart { parts.append(Self.moved(value - start)) }
        if let speed = SeekBar<EmptyView>.fineLabel(fineness) { parts.append(speed) }
        time.show(parts)
        if state.timeBeside {
            played.show([SeekBar<EmptyView>.format(value)])
            left.show(["\u{2212}" + SeekBar<EmptyView>.format(max(0, duration - value))] + (finish.map { [$0] } ?? []))
        }
        // Beside the bar, the row above comes back while scrubbing: how far, and how finely.
        time.isHidden = state.timeBeside && !held
        played.isHidden = !state.timeBeside
        left.isHidden = !state.timeBeside
        updateHeld()
        frameView.show(held ? clock.preview : nil)
        if held { setNeedsLayout() }
    }

    static func moved(_ seconds: Double) -> String { (seconds < 0 ? "\u{2212}" : "+") + SeekBar<EmptyView>.format(abs(seconds)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        // With no row for the time (`barRow` tall), it goes over the bar while scrubbing.
        let bar = bounds.height - Self.barRow, row = bar - Self.gap - Self.timeRow
        var ends: CGFloat = 0
        if state.timeBeside {
            let start = played.sizeThatFits(bounds.size), end = left.sizeThatFits(bounds.size)
            // As wide at both ends, so the bar is centred; its width only changes with another digit.
            ends = max(start.width, end.width) + 12
            played.frame = CGRect(x: 0, y: bar + (Self.barRow - start.height) / 2, width: start.width, height: start.height)
            left.frame = CGRect(x: bounds.width - end.width, y: bar + (Self.barRow - end.height) / 2, width: end.width, height: end.height)
        }
        track.frame = CGRect(x: ends, y: bar, width: max(0, bounds.width - ends * 2), height: Self.barRow)
        placeTime()
        // The frame at the finger, above the time, centred on the handle and kept on screen.
        if let image = frameView.image {
            let size = SeekBar<EmptyView>.previewSize(width: image.width, height: image.height, length: state.previewLength)
            let x = track.frame.minX + (clock.duration > 0 ? track.frame.width * shownPosition / clock.duration : 0)
            frameView.frame = CGRect(x: min(max(0, x - size.width / 2), max(0, bounds.width - size.width)), y: row - size.height - 8, width: size.width, height: size.height)
        }
    }

    /// Only the bar's own row takes touches: the buttons sit over the row above it.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { track.frame.contains(point) }

    // MARK: Dragging

    /// What a finger is dragged along: the bar, or a view of a player layout (`drag(_:across:)`).
    private var lane: (start: CGFloat, width: CGFloat) { other.map { ($0.minX, $0.width) } ?? (track.frame.minX, track.frame.width) }
    private var other: CGRect?

    /// A drag across another view moves through the video as one on the bar does.
    func drag(_ press: UILongPressGestureRecognizer, across view: UIView) {
        other = view.bounds
        handle(press, at: press.location(in: view))
        if drag == nil { other = nil }
    }
    /// As a player layout wants it (`SeekBar({ thickness, knob, track }).font(13).color("#ff5a5f").glass(false)`).
    func restyle(tint: UIColor?, rail: UIColor?, thickness: CGFloat?, knob: CGFloat?, font: (size: CGFloat, weight: UIFont.Weight)?, plain: Bool) {
        track.restyle(tint: tint, rail: rail, thickness: thickness, knob: knob)
        for view in [time, played, left] { view.restyle(font: font.map { (min(22, max(8, $0.size)), $0.weight) }, plain: plain) }
    }

    @objc private func pressed(_ press: UILongPressGestureRecognizer) { other = nil; handle(press, at: press.location(in: self)) }
    private func handle(_ press: UILongPressGestureRecognizer, at location: CGPoint) {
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
        guard clock.duration > 0, lane.width > 0 else { return }
        // From where the video is, wherever the finger lands; a tap that doesn't slide jumps (`finish`).
        let value = min(max(0, clock.scrubbing ?? clock.currentPosition), clock.duration)
        drag = (value, location)
        touched = location
        fineness = 1
        grip.impactOccurred(intensity: 0.6)
        selection.prepare()
        hold(true)
        updateWatch()
        clock.scrub(to: value, secondsPerPoint: clock.duration / lane.width)
        refresh(glides: false)
    }

    private func follow(_ location: CGPoint) {
        guard let begin = drag else { return }
        let duration = clock.duration
        guard duration > 0, lane.width > 0 else { return }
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
        let target = min(max(0, begin.position + (location.x - begin.location.x) / lane.width * duration * fineness), duration)
        guard target != old else { return }
        if ScrubPreview.ticks(from: old, to: target, marks: state.marks, duration: duration) { selection.selectionChanged() }
        clock.scrub(to: target, secondsPerPoint: duration / lane.width * fineness)
        refresh(glides: false)
    }

    private func finish(tapped: Bool) {
        guard drag != nil else { return }
        if tapped, lane.width > 0, clock.duration > 0 {
            clock.scrub(to: clock.duration * min(max(0, (touched.x - lane.start) / lane.width), 1), secondsPerPoint: clock.duration / lane.width)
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
#endif
