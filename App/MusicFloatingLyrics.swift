import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import AVKit
import CoreMedia
import CoreText
import UIKit
#endif

/// What floating lyrics show (#5169): the line being sung and, with Two Lines on, the next; the song's title until the
/// first line, or when it has no timed lyrics. Nil while nothing should show: switched off, no song, paused, or a video
/// playing.
struct MusicFloatingLyricsContent: Equatable {
    var current: String
    var next: String?
    /// The index of the current line, for word timing (nil for the title).
    var index: Int?
    /// Seconds until the next line, for one that scrolls to its end (nil for the title and the last line).
    var seconds: Double?
    var playing: Bool

    @MainActor static func make(_ store: Store) -> MusicFloatingLyricsContent? {
        let music = store.music, look = MusicLyricsLook.shared
        guard look.floating.enabled, store.playing == nil, let track = music.track else { return nil }
        let title = [track.title, track.artistLine].filter { !$0.isEmpty }.joined(separator: " — ")
        guard let lyrics = music.lyrics, lyrics.synced else {
            return MusicFloatingLyricsContent(current: title, next: nil, index: nil, playing: music.isPlaying)
        }
        let shown = lyrics.preview(current: music.currentLyric, showsNext: look.floating.twoLines)
        let next = shown.next.map { lyrics.lines[$0].text }.flatMap { $0.isEmpty ? nil : $0 }
        guard let index = shown.current else {
            return MusicFloatingLyricsContent(current: music.currentLyric == nil ? title : "♪", next: next, index: nil, playing: music.isPlaying)
        }
        let line = lyrics.lines[index].text
        return MusicFloatingLyricsContent(current: line.isEmpty ? "♪" : line, next: next, index: index,
                                          seconds: lyrics.lines.indices.contains(index + 1) ? lyrics.lines[index + 1].time - lyrics.lines[index].time : nil,
                                          playing: music.isPlaying)
    }
}

#if os(macOS)
/// The Mac's floating lyrics: a borderless panel above every app and Space, like QQ Music's desktop lyrics. Unlocked it
/// can be dragged and resized from its edges and shows a lock and a close button under the pointer; locked, clicks go
/// through it. It hides while nothing plays and comes back with the next song.
@MainActor final class MusicFloatingLyricsWindow: NSObject {
    static let shared = MusicFloatingLyricsWindow()
    private static let originKey = "musicFloatingLyricsOrigin"
    private static let sizeKey = "musicFloatingLyricsSize"
    private static let defaultSize = NSSize(width: 760, height: 150)
    private var panel: NSPanel?
    private var store: Store?
    private var hideTask: Task<Void, Never>?

    func start(_ store: Store) {
        guard self.store == nil else { return }
        self.store = store
        observe()
    }

    private struct State: Equatable {
        var visible: Bool
        var locked: Bool
    }

    private var state: State {
        let look = MusicLyricsLook.shared
        guard let store else { return State(visible: false, locked: false) }
        let music = store.music
        return State(visible: look.floating.enabled && store.playing == nil && music.track != nil && (music.isPlaying || music.busy),
                     locked: look.floating.locked)
    }

    private func observe() {
        withObservationTracking { _ = state } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update(); self?.observe() }
        }
        update()
    }

    private func update() {
        let state = state
        if state.visible {
            hideTask?.cancel(); hideTask = nil
            show(locked: state.locked)
        } else if panel?.isVisible == true, hideTask == nil {
            // A pause, or the gap between two songs: hide after a moment, not on every flicker.
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                self?.panel?.orderOut(nil)
                self?.hideTask = nil
            }
        }
        if let panel {
            panel.ignoresMouseEvents = state.locked
        }
    }

    private func show(locked: Bool) {
        if panel == nil, let store { panel = makePanel(store) }
        guard let panel else { return }
        panel.ignoresMouseEvents = locked
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel(_ store: Store) -> NSPanel {
        let size = savedSize() ?? Self.defaultSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        // Hover feedback for the resize edges: the cursor rects need move events to refresh.
        panel.acceptsMouseMovedEvents = true
        panel.title = L10n.text("Floating Lyrics")
        let host = MusicFloatingLyricsHost(rootView: MusicFloatingLyricsView().environment(store))
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.setFrameOrigin(savedOrigin() ?? defaultOrigin())
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didMoveNotification, object: panel)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: .musicFloatingLyricsDidResize, object: panel)
        return panel
    }

    /// Low on the main screen, centred, above the Dock.
    private func defaultOrigin() -> NSPoint {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: screen.midX - currentSize.width / 2, y: screen.minY + 90)
    }

    private func savedOrigin() -> NSPoint? {
        guard let parts = UserDefaults.standard.string(forKey: Self.originKey)?.split(separator: ",").compactMap({ Double($0) }),
              parts.count == 2 else { return nil }
        let point = NSPoint(x: parts[0], y: parts[1])
        // A screen that is gone (an unplugged display) puts it back on the main one.
        let frame = NSRect(origin: point, size: currentSize)
        return NSScreen.screens.contains { $0.visibleFrame.intersects(frame) } ? point : nil
    }

    /// The remembered size, clamped so a hand-edited default cannot hide the lyrics.
    private func savedSize() -> NSSize? {
        guard let parts = UserDefaults.standard.string(forKey: Self.sizeKey)?.split(separator: ",").compactMap({ Double($0) }),
              parts.count == 2 else { return nil }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSSize(width: min(max(parts[0], musicFloatingLyricsMinSize.width), screen.width),
                      height: min(max(parts[1], musicFloatingLyricsMinSize.height), screen.height))
    }

    private var currentSize: NSSize { savedSize() ?? Self.defaultSize }

    @objc private func moved(_ note: Notification) {
        // QA runs share the app's defaults (`-qaIsolatedData` moves files, not defaults): they leave the place alone.
        guard let panel, !UserDefaults.standard.bool(forKey: "qaIsolatedData") else { return }
        UserDefaults.standard.set("\(Int(panel.frame.minX)),\(Int(panel.frame.minY))", forKey: Self.originKey)
    }

    @objc private func resized(_ note: Notification) {
        guard let panel, !UserDefaults.standard.bool(forKey: "qaIsolatedData") else { return }
        UserDefaults.standard.set("\(Int(panel.frame.width)),\(Int(panel.frame.height))", forKey: Self.sizeKey)
    }
}

/// Posted by the panel's host after an edge drag changed the panel's size; the window saves it.
private extension Notification.Name {
    static let musicFloatingLyricsDidResize = Notification.Name("MusicFloatingLyricsDidResize")
}

/// Distance from a panel edge, or corner, where a drag resizes rather than moves.
private let musicFloatingLyricsEdgeInset: CGFloat = 6

/// Below this the two lines stop being readable, so an edge drag clamps here.
private let musicFloatingLyricsMinSize = NSSize(width: 320, height: 80)

/// The panel edges a press sits within, for resizing instead of moving.
private struct MusicFloatingLyricsEdges: OptionSet {
    let rawValue: UInt8
    static let left = MusicFloatingLyricsEdges(rawValue: 1 << 0)
    static let right = MusicFloatingLyricsEdges(rawValue: 1 << 1)
    static let top = MusicFloatingLyricsEdges(rawValue: 1 << 2)
    static let bottom = MusicFloatingLyricsEdges(rawValue: 1 << 3)
}

/// The panel's content: a plain `NSHostingView` plus the dragging `isMovableByWindowBackground` never managed — on a
/// borderless, non-activating panel the press reaches the content view but AppKit doesn't turn it into a window drag,
/// so the lyrics could not be moved at all (#11931). Move the panel by hand while the pointer travels instead; plain
/// clicks pass through to SwiftUI untouched, so the lock and close buttons keep working. A press that starts within a
/// few points of an edge or corner resizes the panel instead (#11945); the matching resize cursor shows on hover.
private final class MusicFloatingLyricsHost<Root: View>: NSHostingView<Root> {
    /// The pointer's last position in screen coordinates; nil while no move drag is under way.
    private var lastDragPoint: NSPoint?
    /// The edges being dragged, with the frame and pointer the resize started from.
    private var resize: (edges: MusicFloatingLyricsEdges, frame: NSRect, mouse: NSPoint)?
    /// Whether a resize cursor is pushed, so mouseUp pops exactly once.
    private var cursorPushed = false
    private var trackingArea: NSTrackingArea?

    /// The edges, if any, the press or pointer sits within.
    private func edges(at event: NSEvent) -> MusicFloatingLyricsEdges {
        let point = convert(event.locationInWindow, from: nil), bounds = self.bounds
        var edges = MusicFloatingLyricsEdges()
        if point.x <= bounds.minX + musicFloatingLyricsEdgeInset { edges.insert(.left) }
        else if point.x >= bounds.maxX - musicFloatingLyricsEdgeInset { edges.insert(.right) }
        if point.y <= bounds.minY + musicFloatingLyricsEdgeInset { edges.insert(.bottom) }
        else if point.y >= bounds.maxY - musicFloatingLyricsEdgeInset { edges.insert(.top) }
        return edges
    }

    private static func cursor(for edges: MusicFloatingLyricsEdges) -> NSCursor {
        if edges.isEmpty { return .arrow }
        if edges == .left || edges == .right { return .resizeLeftRight }
        if edges == .top || edges == .bottom { return .resizeUpDown }
        let corner: NSCursor.FrameResizePosition = edges.contains(.top)
            ? (edges.contains(.left) ? .topLeft : .topRight) : (edges.contains(.left) ? .bottomLeft : .bottomRight)
        return .frameResize(position: corner, directions: .all)
    }

    override func mouseDown(with event: NSEvent) {
        let edges = edges(at: event)
        if edges.isEmpty {
            lastDragPoint = NSEvent.mouseLocation
        } else {
            resize = (edges, window?.frame ?? .zero, NSEvent.mouseLocation)
            Self.cursor(for: edges).push()
            cursorPushed = true
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        guard let panel = window as? NSPanel, !panel.ignoresMouseEvents else { return }
        let now = NSEvent.mouseLocation
        if let resize {
            var frame = resize.frame
            let dx = now.x - resize.mouse.x, dy = now.y - resize.mouse.y
            if resize.edges.contains(.right) { frame.size.width += dx }
            if resize.edges.contains(.left) { frame.origin.x += dx; frame.size.width -= dx }
            if resize.edges.contains(.top) { frame.size.height += dy }
            if resize.edges.contains(.bottom) { frame.origin.y += dy; frame.size.height -= dy }
            // Keep the two lines readable, and the panel inside the screen it is on.
            let screen = NSScreen.screens.first { $0.visibleFrame.intersects(panel.frame) }?.visibleFrame
                ?? NSScreen.main?.visibleFrame ?? frame
            if frame.size.width < musicFloatingLyricsMinSize.width {
                if resize.edges.contains(.left) { frame.origin.x -= musicFloatingLyricsMinSize.width - frame.size.width }
                frame.size.width = musicFloatingLyricsMinSize.width
            }
            if frame.size.width > screen.width {
                if resize.edges.contains(.left) { frame.origin.x -= frame.size.width - screen.width }
                frame.size.width = screen.width
            }
            if frame.size.height < musicFloatingLyricsMinSize.height {
                if resize.edges.contains(.bottom) { frame.origin.y -= musicFloatingLyricsMinSize.height - frame.size.height }
                frame.size.height = musicFloatingLyricsMinSize.height
            }
            if frame.size.height > screen.height {
                if resize.edges.contains(.bottom) { frame.origin.y -= frame.size.height - screen.height }
                frame.size.height = screen.height
            }
            panel.setFrame(frame, display: false)
        } else if let last = lastDragPoint {
            panel.setFrameOrigin(NSPoint(x: panel.frame.minX + now.x - last.x, y: panel.frame.minY + now.y - last.y))
            lastDragPoint = now
        }
    }

    override func mouseUp(with event: NSEvent) {
        let resized = resize?.edges
        resize = nil
        lastDragPoint = nil
        if cursorPushed { NSCursor.pop(); cursorPushed = false }
        super.mouseUp(with: event)
        // A hand-set frame may not post a move or the end of a live resize; ask the window to save both regardless.
        guard let panel = window else { return }
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: panel)
        if resized != nil {
            NotificationCenter.default.post(name: .musicFloatingLyricsDidResize, object: panel)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    // SwiftUI hears the pointer through these too: without them the lock and close buttons would not come and go.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        Self.cursor(for: edges(at: event)).set()
    }

    override func cursorUpdate(with event: NSEvent) {
        super.cursorUpdate(with: event)
        Self.cursor(for: edges(at: event)).set()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        NSCursor.arrow.set()
    }
}

/// Floating Lyrics on and off, and Lock, for the song's menu and the Window menu.
struct MusicFloatingLyricsMenuItems: View {
    var body: some View {
        @Bindable var look = MusicLyricsLook.shared
        Toggle(L10n.text("Floating Lyrics"), isOn: $look.floating.enabled)
        if look.floating.enabled {
            Toggle(L10n.text("Lock Floating Lyrics"), isOn: $look.floating.locked)
        }
    }
}

/// The floating window's lines: large, centred, with a dark outline so they read over any window; the line being sung
/// lights word by word when its lyrics are timed that way.
struct MusicFloatingLyricsView: View {
    @Environment(Store.self) private var store
    @State private var hovering = false

    var body: some View {
        let look = MusicLyricsLook.shared
        let music = store.music
        let content = MusicFloatingLyricsContent.make(store)
        let size = 30 * look.scale
        VStack(spacing: 8 * look.lineSpacing) {
            if let content {
                if let index = content.index, let line = music.lyrics?.lines[index], line.words?.isEmpty == false {
                    MusicLyricText(line: line, fontSize: size, active: true, synced: true, color: look.sung(.white),
                                   music: music, alignment: .center, highlight: look.highlight)
                        .id(index)
                } else {
                    // A line too long for the panel scrolls across it instead of shrinking to half size
                    // and still cutting off (#9434).
                    MusicFloatingScrollingText(text: content.current, font: look.font(size: size, weight: .bold),
                                               color: look.sung(.white), seconds: content.seconds, returns: content.index == nil)
                }
                if let next = content.next {
                    Text(next).font(look.font(size: size * 0.72, weight: .semibold))
                        .foregroundStyle(look.upcoming(.white.opacity(0.78)))
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
            }
        }
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.85), radius: 1.5)
        .shadow(color: .black.opacity(0.4), radius: 4)
        .padding(.horizontal, 28).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Only while unlocked and under the pointer: a plate to grab, as in QQ Music.
            RoundedRectangle(cornerRadius: 16).fill(.black.opacity(hovering && !look.floating.locked ? 0.35 : 0.001))
        }
        .overlay(alignment: .topTrailing) {
            if hovering && !look.floating.locked {
                HStack(spacing: 6) {
                    button("lock.fill", L10n.text("Lock Floating Lyrics")) { look.floating.locked = true }
                    button("xmark", L10n.text("Turn Off Floating Lyrics")) { look.floating.enabled = false }
                }
                .padding(8)
            }
        }
        .onHoverOrTouch($hovering)
        .animation(.easeOut(duration: 0.2), value: hovering)
        .animation(.easeInOut(duration: 0.25), value: content?.current)
        .environment(\.colorScheme, .dark)
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The line being sung (or the title): centred while it fits; when it is wider than the panel it holds a moment, then
/// scrolls until its end shows (#9434). A lyric stays at its end; the title, up for the whole song, goes back to its start.
/// With Reduce Motion it shrinks to fit instead.
private struct MusicFloatingScrollingText: View {
    let text: String
    let font: Font
    let color: Color
    let seconds: Double?
    let returns: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var room: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        if reduceMotion {
            Text(text).font(font).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.5)
        } else {
            scrolling
        }
    }

    private var scrolling: some View {
        let overflow = max(0, textWidth - room)
        return Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            .offset(x: overflow > 0 ? overflow / 2 - offset : 0)
            // `minWidth: 0`: without it the frame grows with the line, and nothing is ever too wide.
            .frame(minWidth: 0, maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .clipped()
            .task(id: "\(text)|\(Int(overflow))") {
                offset = 0
                guard overflow > 0, room > 0 else { return }
                let scroll = LyricLineScroll(overflow: overflow, seconds: seconds, pace: 55)
                try? await Task.sleep(for: .seconds(scroll.hold))
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: scroll.duration - scroll.hold)) { offset = overflow }
                guard returns else { return }
                try? await Task.sleep(for: .seconds(scroll.duration))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.4)) { offset = 0 }
            }
    }
}
#endif

#if os(iOS)
/// Floating lyrics on iPhone and iPad (#5169): Picture in Picture fed with still pictures of the lyric lines, drawn
/// into a small sample buffer only when the line, the play state or the look changes, so it costs next to nothing while
/// a song plays in the background; only a line too wide for the card is drawn at 60 frames a second, while it scrolls. It may start when Yingxia goes to the background while a song plays; never while a
/// video plays (that player has Picture in Picture of its own), and it ends when Yingxia comes back.
@MainActor final class MusicPictureLyrics: NSObject {
    static let shared = MusicPictureLyrics()
    /// Pixels: small, wide enough for a long line at a readable size in the smallest Picture in Picture window.
    /// Two to one rather than the first card's near three to one, which spread across the screen (#9692); a line
    /// too wide for it scrolls, as before.
    private nonisolated static let pixels = CGSize(width: 640, height: 320)
    private var store: Store?
    private let layer = AVSampleBufferDisplayLayer()
    private var host: UIView?
    private var controller: AVPictureInPictureController?
    private var possible: NSKeyValueObservation?
    private var drawn: Frame?

    /// What a picture shows; a new one is drawn only when this changes.
    private struct Frame: Equatable {
        var content: MusicFloatingLyricsContent
        var title: String
        var appearance: MusicLyricsAppearance

        /// The same words in the same look, playing or paused.
        func shows(_ other: Frame) -> Bool {
            var a = self, b = other
            a.content.playing = true; b.content.playing = true
            return a == b
        }
    }

    /// Moves the line being sung when it is too wide for the card (#9434), only while the window floats.
    private var scrollTask: Task<Void, Never>?
    /// Seconds this line has scrolled for, and where that left it (nil: still at its start, cut with an ellipsis). Kept
    /// over a pause.
    private var scrolled: Double = 0
    private var shift: CGFloat?

    func start(_ store: Store) {
        guard self.store == nil, AVPictureInPictureController.isPictureInPictureSupported() || Self.qaCardPath != nil else { return }
        self.store = store
        layer.videoGravity = .resizeAspect
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.didBecomeActiveNotification, object: nil)
        // The Picture in Picture setting governs this window too (#6790), as it does the video player's:
        // read again when defaults change, and once more as the app is about to leave (#3554).
        NotificationCenter.default.addObserver(self, selector: #selector(preferenceChanged), name: UserDefaults.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(preferenceChanged), name: UIApplication.willResignActiveNotification, object: nil)
        observe()
    }

    /// Posted on whichever thread wrote the setting.
    @objc nonisolated private func preferenceChanged() {
        Task { @MainActor [weak self] in self?.update() }
    }

    private func observe() {
        withObservationTracking { _ = frame } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update(); self?.observe() }
        }
        update()
    }

    private var frame: Frame? {
        guard let store, let content = MusicFloatingLyricsContent.make(store) else { return nil }
        return Frame(content: content, title: store.music.track?.title ?? "", appearance: MusicLyricsLook.shared.appearance)
    }

    private func update() {
        // Picture in Picture off in Settings: no window is held at all, so leaving the app floats nothing
        // (#6790, as the video player holds no controller, #3948). Turned on again, the next update sets
        // one up; a window already floating is taken down with the rest.
        guard PictureInPicturePreference.isOn() else { tearDown(); return }
        guard let frame else { tearDown(); return }
        setUp()
        // The frame may already be drawn while the controller was only just made (no key window on the
        // first update): auto-start still has to be armed on it.
        guard frame != drawn else {
            controller?.canStartPictureInPictureAutomaticallyFromInline = frame.content.playing
            return
        }
        let playingChanged = drawn?.content.playing != frame.content.playing
        if drawn?.shows(frame) != true { scrolled = 0; shift = nil }
        drawn = frame
        #if DEBUG
        Self.qaWriteCard(frame)
        #endif
        show(Card(frame), shift: shift)
        startScroll()
        controller?.canStartPictureInPictureAutomaticallyFromInline = frame.content.playing
        if playingChanged { controller?.invalidatePlaybackState() }
    }

    private func show(_ card: Card, shift: CGFloat?) {
        guard let sample = sample(card, shift: shift) else { return }
        if layer.status == .failed { layer.flush() }
        layer.enqueue(sample)
    }

    /// Scrolls the line being sung to its end, once. A title, up for the whole song, then goes back to its start.
    private func startScroll() {
        scrollTask?.cancel(); scrollTask = nil
        guard let drawn, drawn.content.playing, controller?.isPictureInPictureActive == true,
              !UIAccessibility.isReduceMotionEnabled else { return }
        let card = Card(drawn), returns = drawn.content.index == nil
        guard card.overflow > 0 else { return }
        let scroll = LyricLineScroll(overflow: card.overflow, seconds: drawn.content.seconds, pace: 90)
        guard scrolled < scroll.duration else { return }
        let clock = ContinuousClock(), began = clock.now - .seconds(scrolled)
        scrollTask = Task { [weak self] in
            if let self, self.scrolled < scroll.hold { self.show(card, shift: 0) }
            var next = max(clock.now, began + .seconds(scroll.hold))
            while true {
                try? await clock.sleep(until: next, tolerance: .milliseconds(1))
                guard !Task.isCancelled, let self, self.controller?.isPictureInPictureActive == true else { return }
                let elapsed = (clock.now - began) / .seconds(1), shift = scroll.shift(at: elapsed)
                self.scrolled = elapsed; self.shift = shift
                self.show(card, shift: shift)
                if elapsed >= scroll.duration { break }
                next = max(clock.now, next + .seconds(1.0 / 60))
            }
            guard returns else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            self.shift = nil
            self.show(card, shift: nil)
        }
    }

    private func setUp() {
        guard controller == nil else { return }
        // The layer must be in a window for Picture in Picture to take it: a tiny, almost clear view at the screen's
        // corner that takes no touches.
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 4, height: 1.5))
        view.isUserInteractionEnabled = false
        view.alpha = 0.02
        view.accessibilityElementsHidden = true
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        window.addSubview(view)
        host = view
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = false
        self.controller = controller
        #if DEBUG
        // `-qaPictureLyrics 1` starts it as soon as it can, for simulator screenshots.
        if UserDefaults.standard.bool(forKey: "qaPictureLyrics") {
            possible = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
                guard controller.isPictureInPicturePossible else { return }
                Task { @MainActor in self?.controller?.startPictureInPicture() }
            }
        }
        #endif
        Diagnostics.shared.record(.info, "music", "floating lyrics ready")
    }

    private func tearDown() {
        scrollTask?.cancel(); scrollTask = nil
        guard controller != nil || host != nil else { return }
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller = nil
        possible = nil
        layer.flushAndRemoveImage()
        layer.removeFromSuperlayer()
        host?.removeFromSuperview()
        host = nil
        drawn = nil
    }

    /// Back in Yingxia: the lyrics are on its own screens again.
    @objc private func cameBack() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
    }

    #if DEBUG
    /// `-qaPictureLyricsCard <path.png>` writes each card drawn to that file, as the simulator has no Picture in Picture.
    private static var qaCardPath: String? { UserDefaults.standard.string(forKey: "qaPictureLyricsCard") }
    private static func qaWriteCard(_ frame: Frame) {
        guard let path = qaCardPath else { return }
        let width = Int(pixels.width), height = Int(pixels.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        Card(frame).draw(in: context, size: pixels, shift: nil)
        guard let image = context.makeImage() else { return }
        try? UIImage(cgImage: image).pngData()?.write(to: URL(fileURLWithPath: path))
    }
    #else
    private static var qaCardPath: String? { nil }
    #endif

    // MARK: Drawing

    /// Buffers are used again: a line that scrolls draws sixty cards a second.
    private lazy var buffers: CVPixelBufferPool? = {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGImageCompatibilityKey: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true, kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                          kCVPixelBufferWidthKey: Int(Self.pixels.width), kCVPixelBufferHeightKey: Int(Self.pixels.height)] as CFDictionary
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes, &pool)
        return pool
    }()

    private func sample(_ card: Card, shift: CGFloat?) -> CMSampleBuffer? {
        let pixels = Self.pixels, width = Int(pixels.width), height = Int(pixels.height)
        var buffer: CVPixelBuffer?
        guard let buffers, CVPixelBufferPoolCreatePixelBuffer(nil, buffers, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let drawn: Bool = {
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            card.draw(in: context, size: pixels, shift: shift)
            return true
        }()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard drawn else { return nil }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    /// A dark card: the song's title small at the top, the line being sung large and the next line under it, centred. The
    /// lines are set once and drawn as often as the one being sung moves.
    private struct Card {
        private struct Line {
            /// Cut with an ellipsis when it is too wide.
            var fitted: CTLine
            /// The whole line, for the one that scrolls.
            var whole: CTLine
            var width: CGFloat, ascent: CGFloat, descent: CGFloat
            var scrolls: Bool
        }
        private static let margin: CGFloat = 24
        private let lines: [Line]
        private let gap: CGFloat
        /// How much wider the line being sung is than the card.
        let overflow: CGFloat

        init(_ frame: Frame) {
            let appearance = frame.appearance
            let face = MusicLyricsFace(rawValue: appearance.font) ?? .standard
            let scale = CGFloat(min(appearance.scale, 1.3)), room = MusicPictureLyrics.pixels.width - Self.margin * 2
            func cg(_ color: MusicLyricsColor?, _ fallback: CGColor) -> CGColor {
                color.map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) } ?? fallback
            }
            func line(_ text: String, _ font: CTFont, _ color: CGColor, scrolls: Bool = false) -> Line {
                func set(_ text: String) -> CTLine {
                    CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                    ]))
                }
                let whole = set(text)
                var ascent: CGFloat = 0, descent: CGFloat = 0
                let width = CGFloat(CTLineGetTypographicBounds(whole, &ascent, &descent, nil))
                let fitted = width > room ? CTLineCreateTruncatedLine(whole, Double(room), .end, set("…")) ?? whole : whole
                return Line(fitted: fitted, whole: whole, width: width, ascent: ascent, descent: descent, scrolls: scrolls)
            }
            let picked = MusicLyricsFace.weight(appearance.weight)
            func letters(_ size: CGFloat) -> CTFont { picked.map { face.ctFont(size: size, weight: $0) } ?? face.boldFont(size: size) }
            var lines: [Line] = []
            if !frame.title.isEmpty, frame.content.index != nil {
                lines.append(line(frame.title, letters(24), CGColor(gray: 1, alpha: 0.45)))
            }
            let current = line(frame.content.current, letters(50 * scale),
                               cg(appearance.highlightColor ?? appearance.sungColor, CGColor(gray: 1, alpha: 1)), scrolls: true)
            lines.append(current)
            if let next = frame.content.next, !next.isEmpty {
                lines.append(line(next, letters(36 * scale), cg(appearance.upcomingColor, CGColor(gray: 1, alpha: 0.6))))
            }
            self.lines = lines
            gap = 14 * CGFloat(appearance.lineSpacing)
            overflow = max(0, current.width - room)
        }

        /// `shift`: how far the line being sung has moved; nil draws it standing still, cut with an ellipsis.
        func draw(in context: CGContext, size: CGSize, shift: CGFloat?) {
            context.setFillColor(CGColor(red: 0.06, green: 0.07, blue: 0.1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            let total = lines.reduce(0) { $0 + $1.ascent + $1.descent } + gap * CGFloat(max(0, lines.count - 1))
            var top = (size.height + total) / 2
            for line in lines {
                let y = top - line.ascent
                if line.scrolls, overflow > 0, let shift {
                    context.saveGState()
                    context.clip(to: CGRect(x: Self.margin, y: 0, width: size.width - Self.margin * 2, height: size.height))
                    context.textPosition = CGPoint(x: Self.margin - shift, y: y)
                    CTLineDraw(line.whole, context)
                    context.restoreGState()
                } else {
                    let width = CGFloat(CTLineGetTypographicBounds(line.fitted, nil, nil, nil))
                    context.textPosition = CGPoint(x: (size.width - width) / 2, y: y)
                    CTLineDraw(line.fitted, context)
                }
                top -= line.ascent + line.descent + gap
            }
        }
    }
}

extension MusicPictureLyrics: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        MainActor.assumeIsolated {
            guard let music = store?.music, music.isPlaying != playing else { return }
            music.toggle()
        }
    }

    /// A stream without a timeline: Picture in Picture shows play and pause, no scrubber.
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { !(store?.music.isPlaying ?? false) }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated { store?.music.skip(by: skipInterval.seconds) }
        completionHandler()
    }
}

extension MusicPictureLyrics: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { startScroll() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { Diagnostics.shared.record(.info, "music", "floating lyrics didn't start: \(error.localizedDescription)") }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}
#endif
