import SwiftUI
import AVFoundation
import Combine
import CoreText
import TVCore

/// Bullet comments over the video. They follow the player's clock, so the comments pause, seek and change speed with
/// the video; each comment's text is drawn once. Apple TV and iPhone move them as layers (`DanmakuLayers`), the Mac
/// draws them on a canvas every frame.
struct DanmakuOverlay: View {
    let player: AVPlayer
    let comments: [Danmaku]
    var opacity = 0.9
    var revision = ""
    /// The mpv/AetherEngine playback, while it plays the file instead of AVPlayer (#7156): the player's item is
    /// nil then (Apple TV's stand-in aside), so the comments follow the engine's clock, not the player's.
    var engine: MPVPlayback? = nil
    @State private var jumps = 0
    /// The clock runs: paused or waiting for the download, the comments stand still and nothing needs drawing again.
    @State private var running = true
    @State private var engineClock = DanmakuEngineClock()

    /// Whether the clock the comments follow is moving: the engine's while it plays, else AVPlayer's.
    private var clockRunning: Bool {
        if let engine { return engine.started && !engine.paused && !engine.buffering }
        return running
    }

    var body: some View {
        drawing
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification)) { notification in
                guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
                jumps += 1
            }
            .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
                guard engine == nil else { return }
                let next = status == .playing
                if next != running { running = next }
            }
    }

    @ViewBuilder private var drawing: some View {
        #if os(tvOS)
        // The stand-in item keeps the layers' stage on the engine's time, so Apple TV draws as it always has.
        if !Self.drawsCanvas {
            DanmakuLayers(player: player, comments: comments, opacity: opacity, revision: revision, jumps: jumps, running: clockRunning)
                .allowsHitTesting(false).accessibilityHidden(true)
        } else {
            canvas
        }
        #elseif os(iOS)
        // The layers' stage keeps the player item's time, and there is no item while an engine plays: the canvas
        // follows the engine's clock instead (#7156).
        if engine == nil && !Self.drawsCanvas {
            DanmakuLayers(player: player, comments: comments, opacity: opacity, revision: revision, jumps: jumps, running: clockRunning)
                .allowsHitTesting(false).accessibilityHidden(true)
        } else {
            canvas
        }
        #else
        canvas
        #endif
    }

    private var canvas: some View {
        if let engine {
            DanmakuCanvas(comments: comments, revision: revision, opacity: opacity, jumps: jumps, running: clockRunning,
                          clockAt: { [engineClock] host in engineClock.time(of: engine, at: host) },
                          rate: { engine.paused || engine.buffering ? 0 : Double(engine.speed) }) {
                engineClock.time(of: engine, at: CACurrentMediaTime())
            }
        } else {
            DanmakuCanvas(comments: comments, revision: revision, opacity: opacity, jumps: jumps, running: clockRunning,
                          clockAt: { [player] host in Self.time(of: player, at: host) },
                          rate: { [player] in Double(player.rate) }) { player.currentTime().seconds }
        }
    }

    /// `-qaDanmakuCanvas 1` (debug builds) draws the player's comments the old way, one picture a frame, to compare (#3612).
    private static var drawsCanvas: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "qaDanmakuCanvas")
        #else
        false
        #endif
    }

    /// The video's time at `host` (`CACurrentMediaTime`), from the item's own timebase, so it follows rate and pauses.
    static func time(of player: AVPlayer, at host: CFTimeInterval) -> Double {
        guard let timebase = player.currentItem?.timebase else { return player.currentTime().seconds }
        let time = CMSyncConvertTime(CMTime(seconds: host, preferredTimescale: 1_000_000_000), from: CMClockGetHostTimeClock(), to: timebase)
        return time.isNumeric ? time.seconds : player.currentTime().seconds
    }
}

/// The engine's clock for the comments (#7156): `MPVPlayback.position` is sampled four times a second, so between
/// samples the time is carried forward at the engine's speed from the last sample that agreed with it. A seek (or
/// drift past a third of a second) re-anchors on the sample; a speed change re-anchors where the comments are.
@MainActor final class DanmakuEngineClock {
    private var sample = -1.0
    private var anchor = 0.0
    private var anchorHost: CFTimeInterval = 0
    private var anchorSpeed: Float = 1

    func time(of engine: MPVPlayback, at host: CFTimeInterval) -> Double {
        let position = engine.position
        if engine.paused || engine.buffering || !engine.started {
            sample = position; anchor = position; anchorHost = host; anchorSpeed = engine.speed
            return position
        }
        let carried = anchor + (host - anchorHost) * Double(anchorSpeed)
        if engine.speed != anchorSpeed {
            anchor = max(carried, position); anchorHost = host; anchorSpeed = engine.speed; sample = position
        } else if position != sample {
            sample = position
            if sample < 0 || abs(carried - position) > 0.35 {
                anchor = position; anchorHost = host
            }
        }
        return anchor + (host - anchorHost) * Double(anchorSpeed)
    }
}

#if os(tvOS) || os(iOS)
/// The link keeps its target alive: with `self` as the target, the link and its owner only die when `stop()`
/// runs first, so a missed `stop()` leaked the driver or the layer view with its player (#5086). The proxy breaks
/// the cycle — the link holds the proxy, the proxy holds only the step closure, and the closure holds its owner
/// weakly — so the owner can go away, and the link then stops itself on its next tick. No `deinit` backstop: a
/// nonisolated deinit can't touch the main-actor link, and the next tick already invalidates it.
private final class DanmakuDisplayLinkProxy: NSObject {
    private let step: (CADisplayLink) -> Void
    init(step: @escaping (CADisplayLink) -> Void) { self.step = step; super.init() }
    @objc func tick(_ link: CADisplayLink) { step(link) }
}

/// Ticks the danmaku canvas at 60 Hz or more (#2785, #3431). A TimelineView follows the display's refresh rate, so after
/// frame-rate matching drops the display to the video's rate the comments drew at 25 Hz while the controls were hidden
/// (and back at 60 Hz once they showed). Asking for 60+ Hz keeps the canvas smooth while the video plays at its own
/// rate; the link only runs while the clock moves, so a paused video still draws once. #3431: the driver was tvOS-only,
/// so on a ProMotion iPhone the same 25 fps drop happened — the issue title says "tvos" but the device field is
/// iPhone18,1 / iOS 26.7.1, and the release-notes screenshot quotes the tvOS-only fix. Unconfirmed without a device
/// run — it needs the reporter's video and `-qaDisplayCriteria` logs to prove the display-rate mechanism.
@MainActor private final class DanmakuFrameDriver: NSObject, ObservableObject {
    @Published var tick = 0
    /// When the frame being drawn reaches the screen (`CACurrentMediaTime`); 0 before the first tick.
    private(set) var target: CFTimeInterval = 0
    private var link: CADisplayLink?

    func start() {
        guard link == nil else { return }
        let proxy = DanmakuDisplayLinkProxy { [weak self] link in
            guard let self else { link.invalidate(); return }
            // The link fires on the main run loop, as it did with `self` as its target.
            MainActor.assumeIsolated { self.step(link) }
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DanmakuDisplayLinkProxy.tick(_:)))
        // 60, as on the other platforms: faster looked no different and drew twice as often.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    @objc private func step(_ link: CADisplayLink) { target = link.targetTimestamp; tick += 1 }
}
#endif

#if os(tvOS) || os(iOS)
/// The player's comments on Apple TV and iPhone (#3612): a layer per comment holding its text, drawn once, which Core
/// Animation moves on the video's own clock (`AVSynchronizedLayer`). The comments pause, seek and change speed with the
/// picture, and nothing is drawn again while they move. Drawn as one full-screen picture every frame, a busy track kept
/// the main thread drawing a 4K canvas 60 times a second, and on an Apple TV the comments moved in jerks. The engine
/// still decides when each comment comes on and in which lane, a few dozen times a second.
private struct DanmakuLayers: UIViewRepresentable {
    let player: AVPlayer
    let comments: [Danmaku]
    let opacity: Double
    let revision: String
    let jumps: Int
    let running: Bool
    @AppStorage(DanmakuArea.key) private var area = DanmakuArea.standard
    @AppStorage(DanmakuStyle.fontSizeKey) private var fontSize = DanmakuStyle.standardFontSize
    @AppStorage(DanmakuStyle.speedKey) private var speed = DanmakuStyle.standardSpeed
    @AppStorage(DanmakuStyle.scrollKey) private var scroll = true
    @AppStorage(DanmakuStyle.topKey) private var top = true
    @AppStorage(DanmakuStyle.bottomKey) private var bottom = true
    @AppStorage(DanmakuFilter.colorsKey) private var colors = true
    @AppStorage(DanmakuFilter.wordsKey) private var blockedWords = ""
    @AppStorage(DanmakuStyle.spacingKey) private var spacing = DanmakuStyle.standardSpacing
    @AppStorage(DanmakuDensity.key) private var density = DanmakuDensity.standard
    @AppStorage(DanmakuStyle.scriptKey) private var script = DanmakuStyle.standardScript
    @AppStorage(DanmakuFancy.key) private var fancy = false
    @AppStorage(DanmakuFancy.ratioKey) private var fancyRatio = DanmakuFancy.standardRatio

    func makeUIView(context: Context) -> DanmakuLayerView { DanmakuLayerView(player: player) }

    func updateUIView(_ view: DanmakuLayerView, context: Context) {
        let style = DanmakuLayerView.Style(area: area, textScale: DanmakuStyle.textScale(fontSize), spacing: spacing, speed: speed,
                                           scroll: scroll, top: top, bottom: bottom, fancy: fancy, fancyRatio: fancyRatio)
        let filter = DanmakuFilter(colors: colors, words: DanmakuFilter.words(blockedWords), density: density, script: script)
        view.update(player: player, comments: comments, revision: revision, filter: filter, style: style, opacity: opacity,
                    jumps: jumps, running: running)
    }

    static func dismantleUIView(_ view: DanmakuLayerView, coordinator: ()) { view.stop() }
}

/// `DanmakuLayers`' view: the engine's comments as layers on a stage that keeps the player item's time.
final class DanmakuLayerView: UIView {
    struct Style: Equatable {
        var area: DanmakuArea, textScale: Double, spacing: Double, speed: Double, scroll: Bool, top: Bool, bottom: Bool
        var fancy: Bool, fancyRatio: Double
    }
    private struct Load: Equatable { let revision: String, count: Int, filter: DanmakuFilter }
    private var player: AVPlayer
    private let engine = DanmakuEngine()
    /// Its sublayers' animations run on the player item's timeline: they stop, jump and speed up with the video.
    private let stage = AVSynchronizedLayer()
    private var shown: [Int: CALayer] = [:]
    private var link: CADisplayLink?
    private var style: Style?
    private var loaded: Load?
    private var jumps = 0
    private var running = false

    init(player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        stage.masksToBounds = true
        layer.addSublayer(stage)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(player: AVPlayer, comments: [Danmaku], revision: String, filter: DanmakuFilter, style: Style, opacity: Double,
                jumps: Int, running: Bool) {
        self.player = player
        let load = Load(revision: revision, count: comments.count, filter: filter)
        if load != loaded {
            loaded = load
            // Filtering keeps the order and drops comments in place, so a live track still only grows at the end.
            engine.load(filter.apply(comments), revision: "\(revision)|\(filter.colors)|\(filter.density.rawValue)|\(filter.script.rawValue)|\(DanmakuFilter.stored(filter.words))")
        }
        if jumps != self.jumps { self.jumps = jumps; engine.jumped(to: player.currentTime().seconds) }
        self.style = style
        stage.opacity = Float(opacity)
        self.running = running
        if running && window != nil { start() } else { stopLink() }
        place(at: CACurrentMediaTime())
    }

    func stop() { stopLink() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard stage.frame != bounds else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        stage.frame = bounds
        CATransaction.commit()
        place(at: CACurrentMediaTime())
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if running && window != nil { start() } else { stopLink() }
    }

    private func start() {
        guard link == nil else { return }
        let proxy = DanmakuDisplayLinkProxy { [weak self] link in
            guard let self else { link.invalidate(); return }
            // The link fires on the main run loop, as it did with `self` as its target.
            MainActor.assumeIsolated { self.step(link) }
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DanmakuDisplayLinkProxy.tick(_:)))
        // Only to bring comments on and take them off; Core Animation moves them at the screen's own rate.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopLink() { link?.invalidate(); link = nil }

    @objc private func step(_ link: CADisplayLink) { place(at: link.targetTimestamp) }

    /// Brings on the comments due by the video's time at `host` (`CACurrentMediaTime`) and takes off the ones gone.
    private func place(at host: CFTimeInterval) {
        if stage.playerItem !== player.currentItem { stage.playerItem = player.currentItem }
        guard let style, bounds.width > 0, bounds.height > 0 else { return }
        let time = DanmakuOverlay.time(of: player, at: host)
        guard time.isFinite else { return }
        let scale = traitCollection.displayScale
        let sprites = engine.frame(time: time, size: bounds.size, scale: scale, area: style.area, textScale: style.textScale,
                                   spacing: style.spacing, speed: style.speed, scroll: style.scroll, top: style.top, bottom: style.bottom,
                                   rate: Double(player.rate), fancy: style.fancy, fancyRatio: style.fancyRatio)
        var current = Set<Int>()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for sprite in sprites {
            current.insert(sprite.id)
            if shown[sprite.id] == nil { shown[sprite.id] = add(sprite, at: time, scale: scale) }
        }
        for id in shown.keys where !current.contains(id) { shown.removeValue(forKey: id)?.removeFromSuperlayer() }
        CATransaction.commit()
    }

    /// A comment's layer. It rests off the stage; its one animation puts it on for its own stretch of the video's time,
    /// moving leftwards at its speed (a fixed comment stays put), so a seek away from that stretch hides it at once.
    private func add(_ sprite: DanmakuEngine.Sprite, at time: Double, scale: CGFloat) -> CALayer {
        let comment = CALayer()
        comment.contents = sprite.image
        comment.contentsScale = scale
        comment.anchorPoint = .zero
        comment.bounds = CGRect(origin: .zero, size: sprite.frame.size)
        comment.position = CGPoint(x: -sprite.frame.width - 10_000, y: sprite.frame.minY)
        let first = sprite.frame.minX + (time - sprite.start) * sprite.speed
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = CGPoint(x: first, y: sprite.frame.minY)
        move.toValue = CGPoint(x: first - sprite.lifetime * sprite.speed, y: sprite.frame.minY)
        // Item time 0 is written as `AVCoreAnimationBeginTimeAtZero`; Core Animation reads a plain 0 as "now".
        move.beginTime = sprite.start > 0 ? sprite.start : AVCoreAnimationBeginTimeAtZero
        move.duration = sprite.lifetime
        move.isRemovedOnCompletion = false
        // 60 Hz, as the canvas asked of its display link (#2785): left alone, a TV matched to a 25 fps video moves the
        // comments at the video's rate while the controls are hidden.
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        comment.add(move, forKey: "move")
        stage.addSublayer(comment)
        return comment
    }
}
#endif

/// Comments drawn at the moment `clock` gives, in the look and with the filters chosen in Settings › Danmaku and the
/// player's danmaku menus: one set for every track (matched or imported comments, Bilibili videos, live rooms). Both
/// the player's overlay and that page's moving preview, so the preview shows exactly what the player will draw.
struct DanmakuCanvas: View {
    let comments: [Danmaku]
    var revision = ""
    var opacity = DanmakuStyle.standardOpacity
    /// Changes when the player says its time jumped: that catches small seeks that look like ordinary frames. AVPlayer
    /// also says so when only its rate changes (play, a held speed boost and its release), which the engine tells apart.
    var jumps = 0
    /// Whether the clock moves. While it stands still the comments are drawn once, not on every frame (#1428).
    var running = true
    /// The clock at a moment given as `CACurrentMediaTime` (#3405, #3206). On Apple TV and iPhone the comments are placed
    /// for the moment the frame reaches the screen, not the moment it happens to be drawn: read when drawn, a frame drawn
    /// late in its interval and the next one early moved a comment 12 then 5 pixels instead of 9 and 9, and the text shook.
    var clockAt: ((CFTimeInterval) -> Double)? = nil
    /// The player's rate, so the engine can tell a seek from a fast frame's ordinary advance (#6328). The settings
    /// preview plays at 1×.
    var rate: () -> Double = { 1 }
    let clock: () -> Double
    @AppStorage(DanmakuArea.key) private var area = DanmakuArea.standard
    @AppStorage(DanmakuStyle.fontSizeKey) private var fontSize = DanmakuStyle.standardFontSize
    @AppStorage(DanmakuStyle.speedKey) private var speed = DanmakuStyle.standardSpeed
    @AppStorage(DanmakuStyle.scrollKey) private var scroll = true
    @AppStorage(DanmakuStyle.topKey) private var top = true
    @AppStorage(DanmakuStyle.bottomKey) private var bottom = true
    @AppStorage(DanmakuFilter.colorsKey) private var colors = true
    @AppStorage(DanmakuFilter.wordsKey) private var blockedWords = ""
    @AppStorage(DanmakuStyle.spacingKey) private var spacing = DanmakuStyle.standardSpacing
    @AppStorage(DanmakuDensity.key) private var density = DanmakuDensity.standard
    @AppStorage(DanmakuStyle.scriptKey) private var script = DanmakuStyle.standardScript
    @AppStorage(DanmakuFancy.key) private var fancy = false
    @AppStorage(DanmakuFancy.ratioKey) private var fancyRatio = DanmakuFancy.standardRatio
    @State private var engine = DanmakuEngine()
    @Environment(\.displayScale) private var scale
    #if os(tvOS) || os(iOS)
    /// Drives the canvas on Apple TV and iPhone (#2785, #3431), where the TimelineView below follows the display's refresh rate.
    @StateObject private var driver = DanmakuFrameDriver()
    #endif

    private struct Load: Equatable {
        let revision: String, count: Int, filter: DanmakuFilter
    }

    private var filter: DanmakuFilter {
        DanmakuFilter(colors: colors, words: DanmakuFilter.words(blockedWords), density: density, script: script)
    }

    var body: some View {
        Group {
            #if os(tvOS) || os(iOS)
            canvas(at: nil)
            #else
            // At most 60 times a second: on a 120 Hz screen the comments looked no different, and drew twice as often.
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !running)) { timeline in
                canvas(at: timeline.date)
            }
            #endif
        }
        .opacity(opacity)
        // No `ignoresSafeArea` here: it would win over the caller's, and the iPhone keeps comments below the Dynamic Island.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: Load(revision: revision, count: comments.count, filter: filter)) {
            // Filtering keeps the order and drops comments in place, so a live track still only grows at the end.
            let filter = filter
            engine.load(filter.apply(comments), revision: "\(revision)|\(filter.colors)|\(filter.density.rawValue)|\(filter.script.rawValue)|\(DanmakuFilter.stored(filter.words))")
        }
        .onChange(of: jumps) { engine.jumped(to: clock()) }
        #if os(tvOS) || os(iOS)
        .onAppear { if running { driver.start() } }
        .onDisappear { driver.stop() }
        .onChange(of: running) { _, newValue in newValue ? driver.start() : driver.stop() }
        #endif
    }

    /// The comments at the moment `clock` gives. Reading the timeline's date (`tick`), or on Apple TV and iPhone the driver's
    /// tick, makes every frame a new drawing; the clock itself is the caller's.
    private func canvas(at tick: Date?) -> some View {
        Canvas { context, size in
            _ = tick
            #if os(tvOS) || os(iOS)
            _ = driver.tick
            let time = if let clockAt, driver.target > 0, driver.target > CACurrentMediaTime() - 0.1 { clockAt(driver.target) } else { clock() }
            #else
            let time = clock()
            #endif
            guard time.isFinite else { return }
            for sprite in engine.frame(time: time, size: size, scale: scale, area: area, textScale: DanmakuStyle.textScale(fontSize),
                                       spacing: spacing, speed: speed, scroll: scroll, top: top, bottom: bottom, rate: rate(), fancy: fancy, fancyRatio: fancyRatio) {
                context.draw(Image(decorative: sprite.image, scale: scale), in: sprite.frame)
            }
        }
    }
}

/// Whether comments are shown, from Settings and the player's own toggle.
enum DanmakuPreference {
    static let key = "danmakuEnabled"
    /// Danmaku everywhere in the player, its button, panel and menus (#10362): Kubai's speech bubble with words in it.
    /// Subtitles are Kubai's captions screen, so the two don't read as one button twice.
    static let symbol = "text.bubble"
    /// The player's button, crossed out while the comments are hidden (`PlayerIcon`).
    static func symbol(shown: Bool) -> String { shown ? symbol : "text.bubble.off" }
}

#if !os(tvOS)
// The player's menus and sheets on iPhone, iPad and Mac; the TV has its transport menu and Settings › Danmaku.
/// Rows shared by global settings and the playback panel; no comment track needs to be loaded.
struct DanmakuDisplaySettings: View {
    @AppStorage(DanmakuArea.key) private var area = DanmakuArea.standard
    @AppStorage(DanmakuStyle.fontSizeKey) private var fontSize = DanmakuStyle.standardFontSize
    @AppStorage(DanmakuStyle.opacityKey) private var opacity = DanmakuStyle.standardOpacity

    var body: some View {
        Picker(selection: $area) {
            ForEach(DanmakuArea.allCases, id: \.self) { Text($0.title).tag($0) }
        } label: { Label(L10n.text("Danmaku Area"), menuIcon: "rectangle.tophalf.inset.filled") }
        .pickerStyle(.menu)
        .accessibilityIdentifier("danmaku.area")
        DanmakuTextStylePickers(fontSize: $fontSize, opacity: $opacity)
        DanmakuMotionPickers()
    }
}

#if !os(tvOS)
/// Display controls beside the area in the player's menu, for whatever comments are playing.
struct DanmakuStylePickers: View {
    @Bindable var model: CatalogDanmakuModel

    var body: some View {
        DanmakuTextStylePickers(fontSize: $model.fontSize, opacity: $model.opacity)
        DanmakuMotionPickers()
    }
}
#endif

private struct DanmakuTextStylePickers: View {
    @Binding var fontSize: Double
    @Binding var opacity: Double

    var body: some View {
        Picker(selection: $fontSize) {
            ForEach(DanmakuStyle.fontSizes(including: fontSize), id: \.self) { Text(verbatim: "\(Int($0.rounded()))").tag($0) }
        } label: { Label(L10n.text("Text Size"), menuIcon: "textformat.size") }
        .pickerStyle(.menu)
        .accessibilityIdentifier("danmaku.fontSize")
        Picker(selection: $opacity) {
            ForEach(DanmakuStyle.opacities(including: opacity), id: \.self) { Text(verbatim: "\(Int(($0 * 100).rounded()))%").tag($0) }
        } label: { Label(L10n.text("Opacity"), menuIcon: "circle.lefthalf.filled") }
        .pickerStyle(.menu)
        .accessibilityIdentifier("danmaku.opacity")
    }
}

private struct DanmakuMotionPickers: View {
    @AppStorage(DanmakuStyle.speedKey) private var speed = DanmakuStyle.standardSpeed
    @AppStorage(DanmakuStyle.scrollKey) private var scroll = true
    @AppStorage(DanmakuStyle.topKey) private var top = true
    @AppStorage(DanmakuStyle.bottomKey) private var bottom = true
    @AppStorage(DanmakuFilter.colorsKey) private var colors = true
    @AppStorage(DanmakuStyle.spacingKey) private var spacing = DanmakuStyle.standardSpacing
    @AppStorage(DanmakuDensity.key) private var density = DanmakuDensity.standard
    @AppStorage(DanmakuStyle.scriptKey) private var script = DanmakuStyle.standardScript
    @AppStorage(DanmakuFancy.key) private var fancy = false
    @AppStorage(DanmakuFancy.ratioKey) private var fancyRatio = DanmakuFancy.standardRatio

    var body: some View {
        Picker(selection: Binding(get: { DanmakuStyle.clampedSpeed(speed) }, set: { speed = $0 })) {
            ForEach(DanmakuStyle.speeds(including: speed), id: \.self) { Text(verbatim: "\($0.formatted(.number.precision(.fractionLength(0...2))))×").tag($0) }
        } label: { Label(L10n.text("Scroll Speed"), menuIcon: "speedometer") }
        .pickerStyle(.menu)
        .accessibilityIdentifier("danmaku.speed")
        Picker(selection: Binding(get: { DanmakuStyle.lineSpacing(spacing) }, set: { spacing = $0 })) {
            ForEach(DanmakuStyle.spacings, id: \.self) { Text(DanmakuStyle.spacingTitle($0)).tag($0) }
        } label: { Label(L10n.text("Line Spacing"), menuIcon: "arrow.up.and.down") }
        .pickerStyle(.menu)
        .accessibilityIdentifier("danmaku.spacing")
        Picker(selection: $density) {
            ForEach(DanmakuDensity.allCases, id: \.self) { Text($0.title).tag($0) }
        } label: { Label(L10n.text("Density"), menuIcon: "line.3.horizontal.decrease") }
        .pickerStyle(.menu)
        .accessibilityIdentifier("danmaku.density")
        Picker(selection: $script) {
            Text(L10n.text("Original Text")).tag(NovelScript.original)
            Text(L10n.text("Traditional")).tag(NovelScript.traditional)
            Text(L10n.text("Simplified")).tag(NovelScript.simplified)
        } label: { Label(L10n.text("Chinese Script"), menuIcon: "character") }
        .pickerStyle(.menu)
        .accessibilityIdentifier("danmaku.script")
        Toggle(L10n.text("Scrolling Comments"), isOn: $scroll).settingsSwitch().accessibilityIdentifier("danmaku.scroll")
        Toggle(L10n.text("Top Comments"), isOn: $top).settingsSwitch().accessibilityIdentifier("danmaku.top")
        Toggle(L10n.text("Bottom Comments"), isOn: $bottom).settingsSwitch().accessibilityIdentifier("danmaku.bottom")
        Toggle(L10n.text("Colored Comments"), isOn: $colors).settingsSwitch().accessibilityIdentifier("danmaku.colors")
        Toggle(L10n.text("Fancy Comments"), isOn: $fancy).settingsSwitch().accessibilityIdentifier("danmaku.fancy")
        if fancy {
            Picker(selection: Binding(get: { DanmakuFancy.clampedRatio(fancyRatio) }, set: { fancyRatio = $0 })) {
                ForEach(DanmakuFancy.ratios, id: \.self) { Text(DanmakuStyle.percent($0)).tag($0) }
            } label: { Label(L10n.text("How Many Are Fancy"), menuIcon: "line.3.horizontal.decrease") }
            .pickerStyle(.menu)
            .accessibilityIdentifier("danmaku.fancyRatio")
        }
    }
}
#endif

final class DanmakuEngine: @unchecked Sendable {
    struct Sprite {
        let image: CGImage
        /// Where it is at the frame's time.
        let frame: CGRect
        /// The same in every frame while the comment shows, so a layer can stay with it (`DanmakuLayerView`).
        var id = 0
        /// The player's time it came on at, and from there: points a second leftwards (0 for a fixed comment) and how
        /// long it shows.
        var start = 0.0, speed = 0.0, lifetime = 0.0
    }
    private struct Active { let id: Int; let placement: DanmakuLayout.Placement; let image: CGImage; let size: CGSize }
    private let lock = NSLock()
    private var comments: [Danmaku] = []
    private var revision = ""
    private var layout: DanmakuLayout?
    private var size = CGSize.zero
    private var area = DanmakuArea.standard
    private var textScale = 1.0
    private var spacing = DanmakuStyle.standardSpacing
    private var speed = DanmakuStyle.standardSpeed
    private var scroll = true, top = true, bottom = true
    private var fancy = false, fancyRatio = DanmakuFancy.standardRatio
    private var fontSize: CGFloat = 24
    /// The settings preview repeats nine sentences: picked by words alone, most languages would only ever show one style.
    private var sampling: Bool { revision.hasPrefix(DanmakuSamples.revision) }
    private let outline: CGFloat
    init(outline: CGFloat = 6) { self.outline = outline }
    private var next = 0
    private var active: [Active] = []
    private var serial = 0
    private var lastTime = -1.0
    /// When (system uptime) the clock last moved more than `step` beyond what playing at the frame's rate explains
    /// between two frames: a seek, which the player's time-jump notification reports a few frames later.
    private var lastStep = -Double.infinity
    /// The last frame's system uptime and the rate it was playing at, so a step can be told from ordinary advance:
    /// at 4× on the layer view's 15 Hz link a normal frame moves the clock 0.27 s, more than `step` alone (#6328).
    private var lastFrame = -Double.infinity
    private var lastRate = 1.0
    private static let step = 0.25
    /// Rendered text, reused: busy tracks repeat the same few words, and drawing text is the costly part.
    private var images: [String: CGImage] = [:]
    /// What they take in memory. Counted in pictures alone, 400 of a 4K screen's were about 180 MB.
    private var imageBytes = 0
    private static let mostImages = 400, mostImageBytes = 64 << 20
    /// Dense tracks (Dandanplay merges several sites, up to 30,000 comments) would otherwise measure and draw
    /// dozens of comments in one frame and stall it; the rest wait a frame, and those a second late are dropped.
    private static let perFrame = 4, onScreen = 150

    func load(_ comments: [Danmaku], revision: String = "") {
        lock.withLock {
            // Live comments only grow at the end: keep the layout and what is already on screen.
            // A new track or time offset supplies a new revision even when its first comment is unchanged.
            // A live comment that Density or a blocked word hides leaves the filtered list as it was, so the same
            // length counts too: taken for a new track, every such comment cleared the screen, and in a busy room
            // the comments showed for a moment at the right edge and vanished (#4237).
            if revision == self.revision, !self.comments.isEmpty, comments.count >= self.comments.count,
               comments.first == self.comments.first, comments[self.comments.count - 1] == self.comments.last {
                self.comments = comments; return
            }
            // One sent just now, or added further on: everything shown so far is as it was, so it stays on screen.
            if layout != nil, next > 0, next <= comments.count, next <= self.comments.count, comments[..<next] == self.comments[..<next] {
                self.comments = comments; self.revision = revision; return
            }
            self.comments = comments; self.revision = revision; layout = nil
        }
    }

    /// The player's time-jump notification catches small seeks that look like ordinary frame advances. AVPlayer posts it
    /// for every rate change too, with no jump at all: playing after a pause, and the start and end of a held speed
    /// boost. Those keep the comments on screen (#1056); only a clock that moved now, or a moment ago, clears them.
    func jumped(to time: Double) {
        lock.withLock {
            // Where the clock should be if it only played on from the last frame at that frame's rate. A rate change
            // inside the gap (the boost's release) lands short of it by less than the gap times the rate dropped,
            // which `step` covers at these frame rates; a seek lands further off. Long after the last frame (paused),
            // only the distance from it counts.
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = now - lastFrame
            let expected = elapsed < 0.5 ? lastTime + elapsed * lastRate : lastTime
            let moved = !time.isFinite || abs(time - expected) > Self.step || now - lastStep < 0.5
            if moved { layout = nil }
        }
    }

    func frame(time: Double, size: CGSize, scale: CGFloat, area: DanmakuArea = .standard, textScale: Double = 1,
               spacing: Double = DanmakuStyle.standardSpacing,
               speed: Double = DanmakuStyle.standardSpeed, scroll: Bool = true, top: Bool = true, bottom: Bool = true,
               rate: Double = 1, fancy: Bool = false, fancyRatio: Double = DanmakuFancy.standardRatio) -> [Sprite] {
        lock.withLock {
            guard time.isFinite, !comments.isEmpty, size.width > 0, size.height > 0 else { return [] }
            let speed = DanmakuStyle.clampedSpeed(speed), spacing = DanmakuStyle.lineSpacing(spacing)
            // Changes restart at the player's current time; past comments never replay with a new style.
            // Moving back more than a moment, or a large forward jump between frames, also clears the old placements; the
            // player's clock can step back a few milliseconds after a stall or a rate change, and seeks reset it anyway.
            let restarted = layout == nil || area != self.area || textScale != self.textScale || spacing != self.spacing
                || speed != self.speed || scroll != self.scroll || top != self.top || bottom != self.bottom
                || fancy != self.fancy || DanmakuFancy.clampedRatio(fancyRatio) != self.fancyRatio
                || time < lastTime - 0.3 || time > lastTime + 2
            if restarted || size != self.size {
                configure(size: size, area: area, textScale: textScale, spacing: spacing, speed: speed, scroll: scroll, top: top, bottom: bottom, fancy: fancy, fancyRatio: fancyRatio)
                if restarted {
                    active = []
                    next = comments.partitioningIndex { $0.time >= time }
                } else {
                    reflow(at: time)
                }
            }
            // Repeated paused frames draw the same placements without draining a dense track's queue.
            let advances = restarted || time > lastTime
            if !advances, next < comments.count, comments[next].time <= time {
                // Discard the rest of a burst while paused, so resuming cannot replay that backlog.
                next = comments.partitioningIndex { $0.time > time }
            }
            // A step is movement playing at this rate doesn't explain, not movement past a fixed size: at 4× a
            // 15 Hz frame advances the clock 0.27 s, and taken for a seek it cleared the screen when the held
            // boost was released and the player reported its time jump (#6328).
            let now = ProcessInfo.processInfo.systemUptime
            // Only frames close together explain any advance: after a pause, a stall or a seek's wait the gap explains
            // nothing, and any movement past `step` counts as before, so a small seek across that wait still clears.
            let gap = now - lastFrame
            let explained = gap < 0.5 ? gap * rate : 0
            if abs((time - lastTime) - explained) > Self.step { lastStep = now }
            lastTime = time
            lastFrame = now
            lastRate = rate
            var budget = Self.perFrame
            while advances, next < comments.count, comments[next].time <= time {
                let comment = comments[next]
                let shown: Bool
                switch comment.position {
                case .scroll: shown = scroll
                case .top: shown = top
                case .bottom: shown = bottom
                }
                // Filtering precedes measurement, drawing and the frame budget, so hidden types reserve no lanes.
                // Comments passed over (a stall, a skipped frame, a burst) are not shown late.
                guard shown, time - comment.time < 1, active.count < Self.onScreen, var layout else { next += 1; continue }
                guard budget > 0 else { break }
                budget -= 1; next += 1
                let font = fontSize * comment.scale
                // A decorated comment reserves its whole drawn width (a meteor's tail included), so the
                // lane behind it can't rear-end the decoration. The viewer's own comment stays plain:
                // its frame already marks it.
                let kind = fancy && comment.viewer?.mine != true ? DanmakuFancy.kind(for: sampling ? "\(comment.time)" + comment.text : comment.text, ratio: fancyRatio) : nil
                let width = kind.map { DanmakuFancy.width(comment.text, size: font, kind: $0) } ?? DanmakuText.width(comment.text, size: font)
                // Placed at `time`, not the comment's own time, so a comment that waited a frame doesn't start off-screen.
                guard let placement = layout.place(comment, width: width, at: time),
                      let image = image(comment, size: font, scale: scale, kind: kind) else { self.layout = layout; continue }
                self.layout = layout
                serial += 1
                active.append(Active(id: serial, placement: placement, image: image, size: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)))
            }
            guard let layout else { return [] }
            active.removeAll { time - $0.placement.start > layout.duration($0.placement) }
            let lane = layout.laneHeight
            let top = size.height * 0.04
            // Bottom comments rest at the foot of the picture, or of the area when it stops above the lower quarter.
            // A few counted lines have no foot apart from their rows, which bottom comments share with top ones.
            let bottom = area.share < DanmakuArea.threeQuarters.share ? top + max(lane, size.height * 0.96 * area.share) : size.height * 0.92
            return active.map { item in
                let placement = item.placement
                let x: Double, y: Double
                switch placement.comment.position {
                case .scroll: x = layout.width - (time - placement.start) * placement.speed; y = top + Double(placement.lane) * lane
                case .bottom where !layout.bottomSharesTop:
                    x = (layout.width - item.size.width) / 2; y = bottom - Double(placement.lane + 1) * lane
                case .top, .bottom: x = (layout.width - item.size.width) / 2; y = top + Double(placement.lane) * lane
                }
                return Sprite(image: item.image, frame: CGRect(x: x, y: y + (lane - item.size.height) / 2, width: item.size.width, height: item.size.height),
                              id: item.id, start: placement.start, speed: placement.speed, lifetime: layout.duration(placement))
            }
        }
    }

    /// About 43pt on a 1080p TV, 22pt in a small Mac window. From the shorter side: an upright iPhone's full-screen
    /// player is tall and narrow, and its height made the text twice the size it is when the phone is turned.
    /// The chosen text size scales that, and the lanes with it, so larger comments don't overlap.
    static func fontSize(in size: CGSize, textScale: Double) -> CGFloat {
        min(44, max(15, min(size.width, size.height) * 0.04)) * textScale
    }

    /// The part of a picture `size` big that comments use in `area`: from just under the top edge down through its
    /// rows. Settings › Danmaku outlines it on the preview.
    static func areaFrame(in size: CGSize, area: DanmakuArea, textScale: Double, spacing: Double = DanmakuStyle.standardSpacing) -> CGRect {
        let lane = fontSize(in: size, textScale: textScale) * DanmakuStyle.lineSpacing(spacing), top = size.height * 0.04, height = size.height * 0.96
        let rows = area.lines ?? max(1, Int(height * area.share / lane))
        return CGRect(x: 0, y: top, width: size.width, height: min(height, CGFloat(rows) * lane))
    }

    private func image(_ comment: Danmaku, size: CGFloat, scale: CGFloat, kind: DanmakuFancyKind?) -> CGImage? {
        let mine = comment.viewer?.mine == true
        let key = "\(comment.color):\(size):\(scale):\(mine):\(kind?.rawValue ?? ""):\(comment.text)"
        if let image = images[key] { return image }
        let rendered = kind.map { DanmakuFancy.image(comment.text, color: comment.color, size: size, scale: scale, outline: outline, kind: $0) }
            ?? DanmakuText.image(comment.text, color: comment.color, size: size, scale: scale, outline: outline, framed: mine)
        guard let image = rendered else { return nil }
        let bytes = image.bytesPerRow * image.height
        if images.count >= Self.mostImages || imageBytes + bytes > Self.mostImageBytes {
            images.removeAll(keepingCapacity: true)
            imageBytes = 0
        }
        images[key] = image
        imageBytes += bytes
        return image
    }

    private func configure(size: CGSize, area: DanmakuArea, textScale: Double, spacing: Double,
                           speed: Double, scroll: Bool, top: Bool, bottom: Bool, fancy: Bool, fancyRatio: Double) {
        self.size = size; self.area = area; self.textScale = textScale; self.spacing = spacing
        self.speed = speed; self.scroll = scroll; self.top = top; self.bottom = bottom
        self.fancy = fancy; self.fancyRatio = DanmakuFancy.clampedRatio(fancyRatio)
        fontSize = Self.fontSize(in: size, textScale: textScale)
        layout = DanmakuLayout(width: size.width, height: size.height * 0.96, laneHeight: fontSize * spacing, scrollArea: area.share,
                               lines: area.lines, scrollDuration: 9 * DanmakuStyle.scrollDurationMultiplier(speed))
    }

    /// Rotation changes the lanes, not the playback clock. Reserve the new lanes in arrival order at the
    /// original start times. Fresh IDs replace the synchronized layers' old paths in the same transaction.
    private func reflow(at time: Double) {
        guard var layout else { return }
        active = active.compactMap { item in
            let old = item.placement
            let duration = old.speed > 0 ? layout.scrollDuration : layout.fixedDuration
            guard time - old.start <= duration,
                  let placement = layout.place(old.comment, width: old.width, at: old.start) else { return nil }
            serial += 1
            return Active(id: serial, placement: placement, image: item.image, size: item.size)
        }
        self.layout = layout
    }
}

/// Comment text as an image: semibold system type with a thin contrasting outline, as Bilibili draws it.
enum DanmakuText {
    // NSCache is thread-safe; comments are drawn on the main thread anyway.
    nonisolated(unsafe) private static let fonts = NSCache<NSNumber, CTFont>()
    /// Creating the font is far slower than laying out a line, and every comment is measured: keep one per size.
    static func font(_ size: CGFloat) -> CTFont {
        if let font = fonts.object(forKey: size as NSNumber) { return font }
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base
        fonts.setObject(font, forKey: size as NSNumber)
        return font
    }
    private static func line(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
    private static let padding: CGFloat = 3

    static func width(_ text: String, size: CGFloat) -> Double {
        Double(CTLineGetTypographicBounds(line(text, [.init(kCTFontAttributeName as String): font(size)]), nil, nil, nil)) + Double(padding * 2)
    }

    /// `outline` is the edge's width, in percent of the text size. `framed`: a line around it, for the viewer's own.
    static func image(_ text: String, color: UInt32, size: CGFloat, scale: CGFloat, outline edge: CGFloat = 6, framed: Bool = false) -> CGImage? {
        let font = font(size)
        let red = CGFloat(color >> 16 & 0xFF) / 255, green = CGFloat(color >> 8 & 0xFF) / 255, blue = CGFloat(color & 0xFF) / 255
        // Dark comments get a light outline so they stay readable.
        let dark = 0.299 * red + 0.587 * green + 0.114 * blue < 0.25
        let fill = line(text, [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)])
        let outline = line(text, [.init(kCTFontAttributeName as String): font, .init(kCTStrokeWidthAttributeName as String): edge,
                                  .init(kCTStrokeColorAttributeName as String): CGColor(gray: dark ? 1 : 0, alpha: dark ? 0.8 : 0.7)])
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(fill, &ascent, &descent, nil)
        let pixelsWide = Int(((width + padding * 2) * scale).rounded(.up)), pixelsHigh = Int(((ascent + descent + padding * 2) * scale).rounded(.up))
        guard pixelsWide > 0, pixelsHigh > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setLineJoin(.round)
        for drawn in [outline, fill] {
            context.textPosition = CGPoint(x: padding, y: padding + descent)
            CTLineDraw(drawn, context)
        }
        if framed {
            let bounds = CGRect(x: 0, y: 0, width: CGFloat(pixelsWide) / scale, height: CGFloat(pixelsHigh) / scale).insetBy(dx: 0.75, dy: 0.75)
            context.addPath(CGPath(roundedRect: bounds, cornerWidth: 4, cornerHeight: 4, transform: nil))
            context.setStrokeColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 0.9)); context.setLineWidth(1.25)
            context.strokePath()
        }
        return context.makeImage()
    }
}

/// Every comment in time order, following the video. Choosing one plays from just before it.
/// On iPhone and Mac: a dark sheet with the comment count, a density strip of the whole episode
/// (tap it to jump), a search field, and rows marked with each comment's own colour. A playhead line
/// sits among the rows at the current moment, comments still to come are dimmed, and the list keeps up
/// with playback until you scroll it yourself.
struct DanmakuListView: View {
    let player: AVPlayer
    let comments: [Danmaku]
    /// Reports, hides and deletes what Yingxia's viewers sent.
    var viewers: ViewerDanmakuModel? = nil
    var chosen: () -> Void = {}
    /// What came of reporting or deleting one, for a few seconds.
    @State private var notice: String?
    @State private var query = ""
    @State private var now: Double = 0
    @State private var following = true
    @State private var anchor: Int?
    private var shown: [(offset: Int, element: Danmaku)] {
        let all = Array(comments.enumerated())
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? all : all.filter { $0.element.text.localizedCaseInsensitiveContains(text) }
    }

    #if os(tvOS)
    /// The rows that exist: a page around the current moment, grown a page at a time at either end. A lazy stack
    /// alone still kept an identity for every comment (thousands in a busy episode) and, to open at the current
    /// moment, sized every row above it.
    @State private var window: Range<Int> = 0..<0
    /// Rows are added above only once the list has opened at the current moment.
    @State private var placed = false
    private static let page = 100

    var body: some View {
        ScrollViewReader { proxy in
            // Not a List: tvOS puts a square focus background behind list cells. Not glass rows either: the list sits
            // over the playing video and its moving comments, so a glass row blurred a changing picture on every frame
            // and every press of the remote lagged. A plain white plate, as in the TV's own lists.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // The list can get shorter: a reported comment goes.
                    ForEach(window.clamped(to: 0..<comments.count), id: \.self) { index in
                        Button { jump(to: comments[index].time) } label: { tvRow(comments[index]) }
                            .buttonStyle(TVDanmakuRowStyle())
                            .contextMenu { actions(comments[index]) }
                            .id(index)
                            .onAppear { grow(reaching: index, proxy) }
                    }
                }
                .padding(.horizontal, 40).padding(.vertical, 24)
            }
            // Readable over a bright picture.
            .background(.black.opacity(0.55))
            // A TV scroll view draws its rows past its edges; these would run outside the panel.
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
            .onAppear {
                let now = player.currentTime().seconds
                let start = now.isFinite ? comments.firstIndex { $0.time >= now - 1 } ?? max(0, comments.count - 1) : 0
                window = max(0, start - 20)..<min(comments.count, start + Self.page)
                Task { @MainActor in
                    proxy.scrollTo(start, anchor: .top)
                    placed = true
                }
            }
        }
    }

    private func grow(reaching index: Int, _ proxy: ScrollViewProxy) {
        if index == window.upperBound - 1, window.upperBound < comments.count {
            window = window.lowerBound..<min(comments.count, window.upperBound + Self.page)
        } else if placed, index == window.lowerBound, window.lowerBound > 0 {
            // Rows added above push the ones shown down: keep the first one where it was.
            let first = window.lowerBound
            window = max(0, first - Self.page)..<window.upperBound
            Task { @MainActor in proxy.scrollTo(first, anchor: .top) }
        }
    }

    private struct TVDanmakuRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }
        private struct Row: View {
            let configuration: ButtonStyleConfiguration
            @Environment(\.isFocused) private var focused
            var body: some View {
                configuration.label
                    .foregroundStyle(focused ? Color.black : Color.white)
                    .padding(.horizontal, 28).padding(.vertical, 10)
                    .background { if focused { Capsule().fill(.white) } }
                    .scaleEffect(configuration.isPressed ? 0.99 : 1)
            }
        }
    }

    private func tvRow(_ comment: Danmaku) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(Self.clock(comment.time)).monospacedDigit().foregroundStyle(.secondary)
            Circle().fill(Self.tint(comment.color)).frame(width: 10, height: 10)
            Text(comment.text).lineLimit(2).foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 22)
            DanmakuDensityStrip(bins: density, progress: duration > 0 ? now / duration : 0) { fraction in
                following = true
                jump(to: fraction * duration, dismiss: false)
            }
            .padding(.horizontal, 20).padding(.top, 16)
            search.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
            list
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .task {
            // The playhead, twice a second: highlights what is on screen and keeps the list with it.
            while !Task.isCancelled {
                let time = player.currentTime().seconds
                if time.isFinite { now = time }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.text("Danmaku")).font(.title2.weight(.bold))
                Text(notice ?? L10n.text("%d comments", comments.count)).font(.subheadline).foregroundStyle(.white.opacity(0.6))
                    .contentTransition(.opacity).animation(ContinuousMotion.settle, value: notice)
            }
            Spacer()
            Button(action: chosen) {
                Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Close"))
            #if os(macOS)
            .keyboardShortcut(.cancelAction)
            #endif
        }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.5))
            TextField(L10n.text("Filter comments"), text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5)) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Clear"))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.white.opacity(0.1), in: Capsule())
    }

    private var list: some View {
        let items = shown
        let playhead = query.isEmpty ? nowIndex : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items, id: \.offset) { item in
                        if item.offset == playhead { nowLine }
                        Button { jump(to: item.element.time) } label: { row(item.element, upcoming: item.element.time > now + 0.5) }
                            .buttonStyle(DanmakuRowStyle())
                            .contextMenu { actions(item.element) }
                            .overlay(alignment: .trailing) { more(item.element) }
                            .id(item.offset)
                    }
                    if playhead == comments.count { nowLine }
                }
                .padding(.horizontal, 10).padding(.bottom, 80)
            }
            .scrollIndicators(.hidden)
            // Rows fade out under the search field instead of being cut off.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
                    Color.black
                }
            }
            // Scrolling by hand stops following the video until “Back to Now”.
            .onScrollByHand { following = false }
            .overlay {
                if items.isEmpty {
                    EmptyResults.search(query)
                }
            }
            .overlay(alignment: .bottom) {
                if !following, query.isEmpty {
                    Button {
                        following = true
                        follow(proxy, animated: true)
                    } label: {
                        Label(L10n.text("Back to Now"), systemImage: "arrow.down.to.line")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.white, in: Capsule())
                            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.3), value: following)
            .onAppear { follow(proxy, animated: false) }
            .onChange(of: now) { _, _ in if following { follow(proxy, animated: true) } }
            .onChange(of: query) { _, text in if text.isEmpty { follow(proxy, animated: false) } }
        }
    }

    private func row(_ comment: Danmaku, upcoming: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(Self.clock(comment.time))
                .font(.footnote.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.45))
                .frame(minWidth: 44, alignment: .leading)
                .padding(.top, 2)
            RoundedRectangle(cornerRadius: 1.5).fill(Self.tint(comment.color)).frame(width: 3)
            Text(comment.text)
                .font(.body)
                .foregroundStyle(.white)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, comment.viewer == nil ? 0 : 36)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .opacity(upcoming ? 0.42 : 1)
        .contentShape(Rectangle())
    }

    private var nowLine: some View { DanmakuNowLine(time: now) }

    /// Where the playhead falls among the comments: the first one still to come.
    private var nowIndex: Int { comments.partitioningIndex { $0.time > now + 0.5 } }

    private func follow(_ proxy: ScrollViewProxy, animated: Bool) {
        guard query.isEmpty, !comments.isEmpty else { return }
        // The row just after the playhead line, a third of the way down: recent comments above, the next few below.
        let target = min(comments.count - 1, nowIndex)
        guard target != anchor || !animated else { return }
        anchor = target
        if animated { withAnimation(.smooth(duration: 0.4)) { proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.4)) } }
        else { proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.4)) }
    }

    private var duration: Double {
        let length = player.currentItem?.duration.seconds ?? .nan
        return length.isFinite && length > 0 ? length : (comments.last?.time ?? 0) + 1
    }

    /// Comments per stretch of the episode, scaled to the busiest one.
    private var density: [Double] {
        let count = 64
        guard duration > 0, !comments.isEmpty else { return Array(repeating: 0, count: count) }
        var bins = Array(repeating: 0.0, count: count)
        for comment in comments { bins[min(count - 1, max(0, Int(comment.time / duration * Double(count))))] += 1 }
        let peak = bins.max() ?? 1
        return bins.map { ($0 / max(1, peak)).squareRoot() }
    }
    #endif

    @ViewBuilder private func actions(_ comment: Danmaku) -> some View {
        if let viewers { ViewerDanmakuActions(comment: comment, model: viewers) { tell($0) } }
    }
    private func tell(_ text: String) {
        notice = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if notice == text { notice = nil }
        }
    }
    #if !os(tvOS)
    /// A viewer's comment has its choices one tap away, not only behind a long press.
    @ViewBuilder private func more(_ comment: Danmaku) -> some View {
        if comment.viewer != nil, viewers != nil {
            Menu { actions(comment) } label: {
                Image(systemName: "ellipsis").foregroundStyle(.white.opacity(0.6)).frame(width: 40, height: 36).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .padding(.trailing, 4)
            .accessibilityLabel(L10n.text("More"))
        }
    }
    #endif

    static func clock(_ time: Double) -> String {
        Duration.seconds(Int(time)).formatted(.time(pattern: time >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    /// The comment's own colour; the usual white as a quiet grey so coloured ones stand out.
    static func tint(_ color: UInt32) -> Color {
        let red = Double(color >> 16 & 0xFF) / 255, green = Double(color >> 8 & 0xFF) / 255, blue = Double(color & 0xFF) / 255
        return min(red, green, blue) > 0.88 ? Color.white.opacity(0.28) : Color(red: red, green: green, blue: blue)
    }

    private func jump(to time: Double, dismiss: Bool = true) {
        player.seek(to: CMTime(seconds: max(0, time - 1), preferredTimescale: 600))
        if dismiss {
            player.play()
            chosen()
        }
    }
}

#if !os(tvOS)
/// Where the comments gather across the episode, with the playhead; tap or drag to jump there.
private struct DanmakuDensityStrip: View {
    let bins: [Double]
    let progress: Double
    let seek: (Double) -> Void
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, height = geometry.size.height
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(bins.indices, id: \.self) { index in
                    let played = (Double(index) + 0.5) / Double(bins.count) <= progress
                    Capsule()
                        .fill(played ? Brand.cyan : Color.white.opacity(0.22))
                        .frame(height: max(3, bins[index] * height))
                }
            }
            .frame(width: width, height: height, alignment: .bottom)
            .overlay(alignment: .bottomLeading) {
                Capsule().fill(.white).frame(width: 2, height: height + 6)
                    .offset(x: min(width - 2, max(0, progress * width - 1)), y: 3)
                    .shadow(color: .black.opacity(0.4), radius: 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in seek(min(1, max(0, value.location.x / width))) })
        }
        .frame(height: 34)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Danmaku"))
        .accessibilityValue("\(Int(progress * 100))%")
    }
}

/// The playhead among the comments: everything above it has been on screen.
private struct DanmakuNowLine: View {
    let time: Double
    var body: some View {
        HStack(spacing: 10) {
            Text(DanmakuListView.clock(time))
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Brand.cyan, in: Capsule())
            Capsule().fill(Brand.cyan).frame(height: 2)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

private struct DanmakuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension View {
    /// The danmaku list as a sheet over the player: dark, half height first, pulled up for more.
    func danmakuListPresentation() -> some View {
        #if os(iOS)
        self.presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(.ultraThinMaterial)
            .presentationCornerRadius(28)
            .preferredColorScheme(.dark)
            .playerSheetStatusBar()
        #else
        self.frame(width: 520, height: 640)
            .background(Color(white: 0.09))
            .preferredColorScheme(.dark)
        #endif
    }
}
#endif

private extension Array {
    /// The first index where `belongs` becomes true, for an array already sorted by it.
    func partitioningIndex(where belongs: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if belongs(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
