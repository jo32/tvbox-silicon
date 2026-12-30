#if os(macOS)
import AppKit
import CoreText
import Observation
import QuartzCore
import TVCore

enum MacMenuBarStyle: String, CaseIterable {
    case off, minimal, waveform

    static let key = "macMenuBarPlaybackStyle"
    static var note: String {
        L10n.text("Minimal shows only the title. Waveform adds a simulated waveform. Click the title or waveform to pause or resume.")
    }

    var title: String {
        switch self {
        case .off: L10n.text("Turn Off")
        case .minimal: L10n.text("Minimal (Menu Bar)")
        case .waveform: L10n.text("Waveform")
        }
    }
}

/// Shape a long name once, then move it through a fixed viewport so neighboring items stay put.
private struct MacMenuBarTitle {
    private static let width: CGFloat = 120
    private static let height: CGFloat = 18
    private let line: CTLine
    private let scroll: TitleScroll
    private let baseline: CGFloat
    private let fade: CGGradient?

    init?(_ title: String, font: NSFont) {
        let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.black])
        line = CTLineCreateWithAttributedString(text)
        let width = ceil(CTLineGetTypographicBounds(line, nil, nil, nil))
        guard let scroll = TitleScroll(titleWidth: width, shownWidth: Self.width, speed: TitleScroll.speed) else { return nil }
        self.scroll = scroll
        baseline = ((Self.height - font.ascender - font.descender) / 2).rounded()
        fade = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(),
            colorComponents: [0, 0, 0, 1], locations: [0, 1], count: 2)
    }

    func offset(at time: Double) -> CGFloat {
        // Mirror the outward trip so the return is just as readable, with a pause at both ends.
        let period = TitleScroll.leadIn + 2 * scroll.duration + TitleScroll.hold
        let phase = time.truncatingRemainder(dividingBy: period)
        return scroll.offset(at: min(phase, TitleScroll.leadIn + period - phase)).rounded()
    }

    func image(at offset: CGFloat, waveform: NSImage?) -> NSImage {
        let leading = waveform.map { $0.size.width + 5 } ?? 0
        let size = NSSize(width: leading + Self.width, height: Self.height)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            if let waveform {
                waveform.draw(at: NSPoint(x: 0, y: rect.midY - waveform.size.height / 2),
                              from: .zero, operation: .sourceOver, fraction: 1)
            }
            context.saveGState()
            context.clip(to: CGRect(x: leading, y: 0, width: Self.width, height: rect.height))
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: leading - offset, y: baseline)
            CTLineDraw(line, context)
            // Only soften a cut edge. Keep the first and last characters opaque at the stops.
            if let fade {
                context.setBlendMode(.destinationIn)
                let trailing = leading + Self.width
                if offset > 0 {
                    context.drawLinearGradient(fade, start: CGPoint(x: leading, y: 0),
                        end: CGPoint(x: leading + min(8, offset), y: 0), options: [])
                }
                if offset < scroll.distance {
                    context.drawLinearGradient(fade, start: CGPoint(x: trailing, y: 0),
                        end: CGPoint(x: trailing - min(8, scroll.distance - offset), y: 0), options: [])
                }
            }
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// A second display can show a snapshot of the status button, without the animations of its subviews.
/// Publish both animations as one template image so AppKit updates every copy of the menu bar.
@MainActor private final class MacMenuBarAnimation: NSObject {
    private weak var button: NSStatusBarButton?
    private var name: String?
    private var title: MacMenuBarTitle?
    private var showsWaveform = false
    private var elapsed = 0.0
    private var titleStart = 0.0
    private var lastOffset: CGFloat?
    private var lastWave: NSImage?
    private var playing = false
    private var animation: Task<Void, Never>?

    init(button: NSStatusBarButton) {
        self.button = button
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMotion(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    deinit { animation?.cancel() }

    func show(_ name: String, waveform: Bool, playing: Bool) {
        guard let button, name != self.name || waveform != showsWaveform || playing != self.playing else { return }
        if name != self.name {
            self.name = name
            title = MacMenuBarTitle(name, font: button.font ?? .menuBarFont(ofSize: 0))
            titleStart = elapsed
            lastOffset = nil
            button.title = title == nil ? name : ""
            button.toolTip = title == nil ? nil : name
        }
        self.playing = playing
        showsWaveform = waveform
        // A scrolling name is part of the template image. Short names keep AppKit's native text.
        button.imagePosition = button.title.isEmpty ? .imageOnly : (waveform ? .imageLeading : .noImage)
        updateMotion()
    }

    // One small loop shared by all tracks. AppKit supplies the tint and scale for each display.
    private static let frames: [NSImage] = (0..<32).map { index in
        let phase = Double(index) * .pi / 16
        let heights = (0..<5).map { bar -> CGFloat in
            let offset = Double(bar - 2)
            let pulse = cos(phase * 2 + offset * 1.5)
            let ripple = cos(phase * 3 - offset * 1.2)
            return (9 + 3.5 * pulse + 2 * ripple).rounded()
        }
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { rect in
            NSColor.black.setFill()
            for (bar, height) in heights.enumerated() {
                let bounds = NSRect(x: CGFloat(bar) * 4, y: rect.midY - height / 2, width: 2, height: height)
                NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private func render() {
        let wave = showsWaveform ? Self.frames[Int(elapsed * 12) % Self.frames.count] : nil
        let offset = title?.offset(at: elapsed - titleStart) ?? 0
        guard offset != lastOffset || wave !== lastWave else { return }
        lastOffset = offset
        lastWave = wave
        button?.image = title?.image(at: offset, waveform: wave) ?? wave
    }

    @objc private func updateMotion(_: Notification? = nil) {
        animation?.cancel()
        animation = nil
        let reduced = MacMotion.reduced
        if reduced { titleStart = elapsed }
        render()
        guard playing, !reduced, title != nil || showsWaveform else { return }
        let interval = Duration.seconds(1.0 / (title == nil ? 12 : 24))
        animation = Task { [weak self] in
            var last = CACurrentMediaTime()
            while !Task.isCancelled {
                try? await Task.sleep(for: interval, tolerance: .milliseconds(2))
                guard !Task.isCancelled, let self else { return }
                let now = CACurrentMediaTime()
                elapsed += min(now - last, 0.1)
                last = now
                render()
            }
        }
    }
}

/// Follows the same playback window through PiP and library window closures. The system's Now Playing
/// item and media keys remain independent. No position observer is needed.
@MainActor final class MacPlaybackStatusItem: NSObject {
    private weak var store: Store?
    private let video: PlaybackSession
    @StoredSetting(MacMenuBarStyle.key) private var style = MacMenuBarStyle.off
    private var item: NSStatusItem?
    private var animation: MacMenuBarAnimation?

    init(store: Store, video: PlaybackSession) {
        self.store = store
        self.video = video
        super.init()
        update()
    }

    private struct Display {
        let style: MacMenuBarStyle
        let title: String
        let paused: Bool
        let playing: Bool
    }

    private var display: Display? {
        let style = self.style
        guard style != .off, let store, !AppLock.shared.hidesContent else { return nil }
        let privacy = Incognito.shared
        // Like the music widget, observe changes even for tracks without a source.
        _ = privacy.isOn
        let paused: Bool, playing: Bool, name: String, mayShowTitle: Bool
        if let channel = store.playing {
            guard video.error == nil, !video.loading || video.showsPicture else { return nil }
            paused = video.paused
            playing = !paused && !video.buffering
            name = channel.name
            mayShowTitle = privacy.remembers(playing: channel.historyContext)
        } else {
            let music = store.music
            guard !NovelReadAloud.shared.isActive, let track = music.track else { return nil }
            let phase = music.phase
            paused = phase == .paused
            playing = phase == .playing
            guard playing || paused || phase == .loading else { return nil }
            name = track.title
            mayShowTitle = privacy.remembers(music: track.source?.context)
        }
        let title = mayShowTitle ? name.split(whereSeparator: \.isWhitespace).joined(separator: " ") : ""
        // A text-only item has nothing to show for a private or untitled track.
        guard style == .waveform || !title.isEmpty else { return nil }
        return Display(style: style, title: title, paused: paused, playing: playing)
    }

    private func update() {
        let current = withObservationTracking { display } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update() }
        }
        guard let current else {
            animation = nil
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        guard let button = item?.button else { return }
        if animation == nil {
            button.target = self
            button.action = #selector(toggle)
            animation = MacMenuBarAnimation(button: button)
        }
        animation?.show(current.title, waveform: current.style == .waveform, playing: current.playing)
        let action = current.paused ? L10n.text("Play") : L10n.text("Pause")
        button.setAccessibilityLabel([L10n.text("Yingxia"), current.title, action].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @objc private func toggle() {
        guard let store, display != nil else { return }
        if store.playing != nil { video.togglePlayback() } else { store.music.toggle() }
    }
}
#endif
