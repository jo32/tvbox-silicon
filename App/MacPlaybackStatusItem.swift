#if os(macOS)
import AppKit
import Observation
import QuartzCore
import SwiftUI
import TVCore

/// What plays, in the Mac's menu bar (#11141): off unless chosen in Settings.
enum MacMenuBarStyle: String, CaseIterable {
    case off, minimal, waveform

    static let key = "macMenuBarPlaybackStyle"
    static var note: String {
        L10n.text("Shows what is playing in the menu bar. Click it for the timeline and controls, or right-click to play or pause.")
    }

    var title: String {
        switch self {
        case .off: L10n.text("Turn Off")
        case .minimal: L10n.text("Minimal (Menu Bar)")
        case .waveform: L10n.text("Waveform")
        }
    }
}

/// Five bars that move while something plays. Core Animation runs them, so the app does no work per frame.
private final class MenuBarWave: NSView {
    static let size = NSSize(width: 18, height: 16)
    private static let heights: [CGFloat] = [6, 11, 14, 9, 5]
    private static let resting: [CGFloat] = [4, 6, 8, 6, 4]
    private static let durations: [Double] = [0.46, 0.58, 0.41, 0.64, 0.52]
    private let bars = (0..<5).map { _ in CALayer() }
    var moving = false { didSet { if moving != oldValue { update() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for (index, bar) in bars.enumerated() {
            bar.cornerRadius = 1
            bar.position = CGPoint(x: CGFloat(index) * 4 + 1, y: Self.size.height / 2)
            layer?.addSublayer(bar)
        }
        update()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The button under it takes the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// The menu bar is light or dark by what is behind it, not by the app's appearance.
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tint() }
    /// A view taken out of its window loses its animations.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); update() }

    private func tint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = NSColor.labelColor.cgColor
            CATransaction.begin(); CATransaction.setDisableActions(true)
            bars.forEach { $0.backgroundColor = color }
            CATransaction.commit()
        }
    }

    private func update() {
        tint()
        for (index, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "wave")
            bar.bounds = CGRect(x: 0, y: 0, width: 2, height: moving ? Self.heights[index] : Self.resting[index])
            guard moving else { continue }
            let wave = CABasicAnimation(keyPath: "transform.scale.y")
            wave.fromValue = 0.35
            wave.toValue = 1
            wave.duration = Self.durations[index]
            wave.autoreverses = true
            wave.repeatCount = .infinity
            wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bar.add(wave, forKey: "wave")
        }
    }
}

/// Follows the playback window through Picture in Picture and closed library windows. The system's Now Playing item and
/// the media keys stay as they are.
@MainActor final class MacPlaybackStatusItem: NSObject, NSPopoverDelegate {
    /// A longer name ends in an ellipsis, so the items beside it stay put; the panel shows it whole.
    private static let titleWidth: CGFloat = 150
    private weak var store: Store?
    private let video: PlaybackSession
    @StoredSetting(MacMenuBarStyle.key) private var style = MacMenuBarStyle.off
    private var item: NSStatusItem?
    private var wave: MenuBarWave?
    private var popover: NSPopover?
    private var closed = 0.0
    private var outsideClicks: Any?

    init(store: Store, video: PlaybackSession) {
        self.store = store
        self.video = video
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motionChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        update()
        #if DEBUG
        // `-qaMenuBarPanel <s>` opens the panel that long after something plays, for screenshots.
        let delay = UserDefaults.standard.double(forKey: "qaMenuBarPanel")
        if delay > 0 {
            Task { [weak self] in
                while self?.display == nil { try? await Task.sleep(for: .seconds(1)) }
                try? await Task.sleep(for: .seconds(delay))
                self?.open()
            }
        }
        #endif
    }

    private struct Display {
        let style: MacMenuBarStyle
        let title: String
        let paused: Bool
        let playing: Bool
    }

    /// Stays while the next episode or song loads: an item that left would move the ones beside it.
    private var display: Display? {
        let style = self.style
        guard style != .off, let store, !AppLock.shared.hidesContent else { return nil }
        let playback = MenuBarPlayback(store: store, video: video)
        guard playback.isActive else { return nil }
        let title = playback.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Display(style: style, title: title, paused: playback.paused, playing: playback.playing)
    }

    private func update() {
        let current = withObservationTracking { display } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update() }
        }
        guard let current else {
            popover?.close()
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            wave = nil
            return
        }
        if item == nil {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item?.button?.target = self
            item?.button?.action = #selector(clicked)
            item?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        guard let button = item?.button else { return }
        show(current, in: button)
        let action = current.paused ? L10n.text("Play") : L10n.text("Pause")
        button.setAccessibilityLabel([L10n.text("Yingxia"), current.title].filter { !$0.isEmpty }.joined(separator: ", "))
        button.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: action) { [weak self] in
            MainActor.assumeIsolated { self?.togglePlayback() }
            return true
        }])
    }

    private func show(_ current: Display, in button: NSStatusBarButton) {
        let short = Self.shortened(current.title, font: button.font ?? .menuBarFont(ofSize: 0))
        if button.title != short { button.title = short }
        button.toolTip = short == current.title ? nil : current.title
        guard current.style == .waveform else {
            wave?.removeFromSuperview()
            wave = nil
            button.image = nil
            return
        }
        if wave == nil {
            // An empty picture keeps the bars' place in the button's own layout.
            button.image = NSImage(size: NSSize(width: MenuBarWave.size.width + 4, height: MenuBarWave.size.height))
            let bars = MenuBarWave(frame: NSRect(origin: .zero, size: MenuBarWave.size))
            button.addSubview(bars)
            wave = bars
        }
        button.imagePosition = short.isEmpty ? .imageOnly : .imageLeading
        button.layoutSubtreeIfNeeded()
        if let frame = (button.cell as? NSButtonCell)?.imageRect(forBounds: button.bounds) {
            wave?.setFrameOrigin(NSPoint(x: frame.minX, y: ((button.bounds.height - MenuBarWave.size.height) / 2).rounded()))
        }
        wave?.moving = current.playing && !MacMotion.reduced
    }

    private static func shortened(_ title: String, font: NSFont) -> String {
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        guard width(title) > titleWidth else { return title }
        var low = 0, high = title.count
        while low < high {
            let middle = (low + high + 1) / 2
            if width(title.prefix(middle) + "…") <= titleWidth { low = middle } else { high = middle - 1 }
        }
        return title.prefix(low).trimmingCharacters(in: .whitespaces) + "…"
    }

    @objc private func motionChanged() { update() }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { return togglePlayback() }
        // The press that closed the panel ends here too.
        guard popover == nil, CACurrentMediaTime() - closed > 0.25 else { popover?.performClose(nil); return }
        open()
    }

    private func togglePlayback() {
        guard let store, display != nil else { return }
        MenuBarPlayback(store: store, video: video).toggle()
    }

    func open() {
        guard popover == nil, let store, let button = item?.button, display != nil else { return }
        let host = NSHostingController(rootView: MenuBarPlayerPanel(video: video) { [weak self] in self?.popover?.performClose(nil) }
            .environment(store))
        host.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !MacMotion.reduced
        popover.contentViewController = host
        popover.delegate = self
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Not activated: that would bring the app's windows over what the viewer is doing. A click in another app is then
        // not heard by the popover itself.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.popover?.performClose(nil) }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        popover = nil
        closed = CACurrentMediaTime()
    }
}

/// The video or the song that plays, as the menu bar shows and controls it. A video goes before a song.
@MainActor struct MenuBarPlayback {
    let store: Store
    let video: PlaybackSession
    private var music: MusicPlaybackSession { store.music }
    private var channel: Channel? { store.playing }

    var isActive: Bool {
        channel != nil || (!NovelReadAloud.shared.isActive && music.track != nil && music.phase != .idle)
    }
    var paused: Bool { channel != nil ? video.paused : music.phase == .paused }
    var playing: Bool {
        channel != nil ? !video.paused && !video.buffering && !video.loading && video.error == nil : music.phase == .playing
    }
    var waiting: Bool {
        channel != nil ? video.error == nil && (video.loading && !video.showsPicture) : music.busy && !music.isPlaying
    }
    /// Incognito keeps the name and the cover out of the menu bar.
    var concealed: Bool {
        let privacy = Incognito.shared
        // Observed even for a song without a source.
        _ = privacy.isOn
        if let channel { return !privacy.remembers(playing: channel.historyContext) }
        return !privacy.remembers(music: music.track?.source?.context)
    }
    var title: String {
        if concealed { return L10n.text("Incognito") }
        if let channel { return channel.historyContext?.displayVideoName ?? channel.name }
        return music.track?.title ?? ""
    }
    var subtitle: String {
        if concealed { return "" }
        if let channel {
            let episode = channel.historyContext?.episodeName ?? (channel.group.isEmpty ? "" : channel.displayGroup)
            return episode == title ? "" : episode
        }
        return music.failure ?? MusicMacNowPlaying.byline(music.track)
    }
    var isVideo: Bool { channel != nil }
    var isLive: Bool { channel != nil && video.isLive }
    var duration: Double { channel != nil ? video.duration : music.duration ?? 0 }
    var position: Double { channel != nil ? video.position : music.seekingTo ?? music.position }

    func toggle() {
        if channel != nil { video.togglePlayback() } else if music.failure != nil { music.retry() } else { music.toggle() }
    }
    func seek(to seconds: Double) {
        if channel != nil { video.seekPlayback(to: seconds) } else { music.seek(to: seconds) }
    }
    /// The step before or after, nil without one.
    func step(back: Bool) -> (title: String, go: () -> Void)? {
        if let channel {
            guard let step = store.step(back: back, from: channel, session: video), !step.busy else { return nil }
            return (step.title(back: back), { step.go() })
        }
        guard back || music.canAdvance else { return nil }
        return (L10n.text(back ? "Previous Song" : "Next Song"), { back ? music.previous() : music.next() })
    }
    func openPlayer() {
        if channel != nil { return PlayerWindowController.shared.bringForward() }
        MusicMiniWindow.showMain()
        if music.track != nil { music.presentsPlayer = true }
    }
}

/// Under the menu bar item: what plays, where it is, and its controls.
private struct MenuBarPlayerPanel: View {
    @Environment(Store.self) private var store
    let video: PlaybackSession
    let close: () -> Void

    var body: some View {
        let playback = MenuBarPlayback(store: store, video: video)
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                artwork(playback)
                VStack(alignment: .leading, spacing: 3) {
                    Text(playback.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    if !playback.subtitle.isEmpty {
                        Text(playback.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MenuBarButton(symbol: "arrow.up.left.and.arrow.down.right", label: L10n.text("Open Player"), size: 12, frame: 28) {
                    close()
                    playback.openPlayer()
                }
            }
            // Every song or film has the same three rows, so Next never moves the buttons under the pointer.
            MenuBarTimeline(video: video)
            controls(playback)
        }
        .padding(14)
        .frame(width: 304)
        .tint(Brand.accent)
    }

    @ViewBuilder private func artwork(_ playback: MenuBarPlayback) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Group {
            if playback.concealed {
                shape.fill(.quaternary).overlay { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
            } else if playback.isVideo {
                let context = store.playing?.historyContext
                PosterImage(url: context?.poster ?? store.playing?.logo, headers: context?.posterHeaders ?? [:],
                            symbol: playback.isLive ? "tv" : "film", shape: 1)
            } else {
                MusicArtwork(url: store.music.track?.artwork, size: 56)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    private func controls(_ playback: MenuBarPlayback) -> some View {
        let back = playback.step(back: true), next = playback.step(back: false)
        let skips = playback.isVideo && !playback.isLive
        let seconds = SkipInterval.current()
        return HStack(spacing: 10) {
            MenuBarButton(symbol: "backward.end.fill", label: back?.title ?? L10n.text("Previous Song"), size: 14) { back?.go() }
                .disabled(back == nil)
            if skips {
                MenuBarButton(symbol: SkipInterval.symbol(forward: false, seconds: seconds), label: L10n.text("Back %@ seconds", String(Int(seconds))), size: 16) { video.skip(-seconds) }
            }
            if playback.waiting {
                ProgressView().appControlSize(.small).frame(width: 40, height: 40)
            } else {
                MenuBarButton(symbol: playback.paused || !playback.playing && video.error != nil ? "play.fill" : "pause.fill",
                              label: L10n.text(playback.paused ? "Play" : "Pause"), size: 20, frame: 40) { playback.toggle() }
            }
            if skips {
                MenuBarButton(symbol: SkipInterval.symbol(forward: true, seconds: seconds), label: L10n.text("Forward %@ seconds", String(Int(seconds))), size: 16) { video.skip(seconds) }
            }
            MenuBarButton(symbol: "forward.end.fill", label: next?.title ?? L10n.text("Next Song"), size: 14) { next?.go() }
                .disabled(next == nil)
        }
    }
}

/// The line that is dragged, with its times; LIVE for a live channel. On its own, so the panel around it isn't drawn again
/// every second.
private struct MenuBarTimeline: View {
    @Environment(Store.self) private var store
    let video: PlaybackSession
    @State private var dragged: Double?
    @State private var hovering = false
    @State private var settling: Task<Void, Never>?

    var body: some View {
        let playback = MenuBarPlayback(store: store, video: video)
        let duration = playback.duration.isFinite ? playback.duration : 0
        let position = min(dragged ?? playback.position, duration)
        VStack(spacing: 3) {
            if playback.isLive {
                HStack(spacing: 6) {
                    Circle().fill(Brand.rose).frame(width: 6, height: 6)
                    Text(L10n.text("LIVE")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 31)
            } else {
                line(position: position, duration: duration, playback)
                HStack {
                    Text(duration > 0 ? Self.time(position) : "--:--")
                    Spacer()
                    Text(duration > 0 ? "-" + Self.time(duration - position) : "--:--")
                }
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
        }
    }

    private func line(position: Double, duration: Double, _ playback: MenuBarPlayback) -> some View {
        GeometryReader { proxy in
            let wide = hovering || dragged != nil
            Capsule().fill(Color.primary.opacity(0.14))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(wide ? 0.9 : 0.6))
                        .frame(width: duration > 0 ? proxy.size.width * position / duration : 0)
                }
                .clipShape(Capsule())
                .frame(height: wide ? 7 : 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        settling?.cancel()
                        dragged = min(1, max(0, value.location.x / proxy.size.width)) * duration
                    }
                    .onEnded { _ in
                        guard let target = dragged else { return }
                        playback.seek(to: target)
                        // The player says the old place for a moment longer.
                        settling = Task {
                            try? await Task.sleep(for: .milliseconds(500))
                            if !Task.isCancelled { dragged = nil }
                        }
                    })
        }
        .frame(height: 15)
        .onHover { hovering = $0 && duration > 0 }
        .animation(MacMotion.reduced ? nil : .easeOut(duration: 0.15), value: hovering)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Playback Position"))
        .accessibilityValue(Self.time(position))
        .accessibilityAdjustableAction { direction in
            let step = SkipInterval.current()
            playback.seek(to: min(duration, max(0, position + (direction == .increment ? step : -step))))
        }
    }

    private static func time(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        guard total >= 3600 else { return MusicTime.text(seconds) }
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}

private struct MenuBarButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 14
    var frame: CGFloat = 34
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            PlayerIcon.image(symbol)
                .font(.system(size: size, weight: .semibold))
                .opacity(enabled ? 1 : 0.3)
                .frame(width: frame, height: frame)
                .background(Color.primary.opacity(hovering && enabled ? 0.1 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
#endif
