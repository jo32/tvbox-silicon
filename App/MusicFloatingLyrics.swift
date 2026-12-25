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
        return MusicFloatingLyricsContent(current: line.isEmpty ? "♪" : line, next: next, index: index, playing: music.isPlaying)
    }
}

#if os(macOS)
/// The Mac's floating lyrics: a borderless panel above every app and Space, like QQ Music's desktop lyrics. Unlocked it
/// can be dragged and shows a lock and a close button under the pointer; locked, clicks go through it. It hides while
/// nothing plays and comes back with the next song.
@MainActor final class MusicFloatingLyricsWindow: NSObject {
    static let shared = MusicFloatingLyricsWindow()
    private static let originKey = "musicFloatingLyricsOrigin"
    private static let size = NSSize(width: 760, height: 150)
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
            panel.isMovableByWindowBackground = !state.locked
        }
    }

    private func show(locked: Bool) {
        if panel == nil, let store { panel = makePanel(store) }
        guard let panel else { return }
        panel.ignoresMouseEvents = locked
        panel.isMovableByWindowBackground = !locked
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel(_ store: Store) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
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
        panel.title = L10n.text("Floating Lyrics")
        let host = NSHostingView(rootView: MusicFloatingLyricsView().environment(store))
        host.frame = NSRect(origin: .zero, size: Self.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.setFrameOrigin(savedOrigin() ?? defaultOrigin())
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didMoveNotification, object: panel)
        return panel
    }

    /// Low on the main screen, centred, above the Dock.
    private func defaultOrigin() -> NSPoint {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: screen.midX - Self.size.width / 2, y: screen.minY + 90)
    }

    private func savedOrigin() -> NSPoint? {
        guard let parts = UserDefaults.standard.string(forKey: Self.originKey)?.split(separator: ",").compactMap({ Double($0) }),
              parts.count == 2 else { return nil }
        let point = NSPoint(x: parts[0], y: parts[1])
        // A screen that is gone (an unplugged display) puts it back on the main one.
        let frame = NSRect(origin: point, size: Self.size)
        return NSScreen.screens.contains { $0.visibleFrame.intersects(frame) } ? point : nil
    }

    @objc private func moved(_ note: Notification) {
        // QA runs share the app's defaults (`-qaIsolatedData` moves files, not defaults): they leave the place alone.
        guard let panel, !UserDefaults.standard.bool(forKey: "qaIsolatedData") else { return }
        UserDefaults.standard.set("\(Int(panel.frame.minX)),\(Int(panel.frame.minY))", forKey: Self.originKey)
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
                                               color: look.sung(.white))
                }
                if let next = content.next {
                    MusicFloatingScrollingText(text: next, font: look.font(size: size * 0.72, weight: .semibold),
                                               color: look.upcoming(.white.opacity(0.78)))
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
        .onHover { hovering = $0 }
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

/// One floating line: centred while it fits; when it is wider than the panel it holds a moment, scrolls
/// across until its end shows, holds again and returns (#9434). The text is measured once per line.
private struct MusicFloatingScrollingText: View {
    let text: String
    let font: Font
    let color: Color
    @State private var textWidth: CGFloat = 0
    @State private var room: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        let overflow = max(0, textWidth - room)
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear { textWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in textWidth = width }
                }
            }
            .offset(x: overflow > 0 ? -room / 2 + textWidth / 2 - offset : 0)
            .frame(maxWidth: .infinity)
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear { room = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in room = width }
                }
            }
            .clipped()
            .task(id: "\(text)|\(Int(overflow))") {
                offset = 0
                guard overflow > 0 else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.2))
                    guard !Task.isCancelled else { return }
                    withAnimation(.linear(duration: Double(overflow) / 55)) { offset = overflow }
                    try? await Task.sleep(for: .seconds(Double(overflow) / 55 + 1.2))
                    guard !Task.isCancelled else { return }
                    offset = 0
                }
            }
    }
}
#endif

#if os(iOS)
/// Floating lyrics on iPhone and iPad (#5169): Picture in Picture fed with still pictures of the lyric lines, drawn
/// into a small sample buffer only when the line, the play state or the look changes, so it costs next to nothing while
/// a song plays in the background. It may start when Yingxia goes to the background while a song plays; never while a
/// video plays (that player has Picture in Picture of its own), and it ends when Yingxia comes back.
@MainActor final class MusicPictureLyrics: NSObject {
    static let shared = MusicPictureLyrics()
    /// Pixels: small, wide enough for a long line at a readable size in the smallest Picture in Picture window.
    private static let pixels = CGSize(width: 720, height: 270)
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
        /// Tenths of a second since this line appeared, while a line too wide for the card scrolls
        /// across it (#9434); 0 when every line fits, so a fitting song still draws once per line.
        var phase = 0
    }

    private var scrollTask: Task<Void, Never>?
    private var scrollPhase = 0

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

    @objc private func preferenceChanged() {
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
        // A new line starts its scroll from the beginning; a line that fits never starts one.
        scrollPhase = 0
        scrollTask?.cancel(); scrollTask = nil
        drawn = frame
        if frame.content.playing, Self.overflows(frame) {
            scrollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self, !Task.isCancelled, var current = self.frame, current.content.playing,
                          Self.overflows(current) else { return }
                    self.scrollPhase += 1
                    current.phase = self.scrollPhase
                    self.drawn = current
                    if let sample = Self.sample(current) {
                        if self.layer.status == .failed { self.layer.flush() }
                        self.layer.enqueue(sample)
                    }
                }
            }
        }
        #if DEBUG
        Self.qaWriteCard(frame)
        #endif
        if let sample = Self.sample(frame) {
            if layer.status == .failed { layer.flush() }
            layer.enqueue(sample)
        }
        controller?.canStartPictureInPictureAutomaticallyFromInline = frame.content.playing
        if playingChanged { controller?.invalidatePlaybackState() }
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
        draw(frame, in: context, size: pixels)
        guard let image = context.makeImage() else { return }
        try? UIImage(cgImage: image).pngData()?.write(to: URL(fileURLWithPath: path))
    }
    #else
    private static var qaCardPath: String? { nil }
    #endif

    // MARK: Drawing

    private static func sample(_ frame: Frame) -> CMSampleBuffer? {
        let width = Int(pixels.width), height = Int(pixels.height)
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGImageCompatibilityKey: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let drawn: Bool = {
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            draw(frame, in: context, size: pixels)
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

    /// Whether any line is wider than the card, measured at the sizes `draw` uses: only then does the
    /// scroll clock run.
    private static func overflows(_ frame: Frame) -> Bool {
        let appearance = frame.appearance
        let face = MusicLyricsFace(rawValue: appearance.font) ?? .standard
        let scale = CGFloat(min(appearance.scale, 1.3))
        var lines: [(String, CTFont)] = []
        if !frame.title.isEmpty, frame.content.index != nil { lines.append((frame.title, face.boldFont(size: 24))) }
        lines.append((frame.content.current, face.boldFont(size: 50 * scale)))
        if let next = frame.content.next, !next.isEmpty { lines.append((next, face.boldFont(size: 36 * scale))) }
        let room = Double(pixels.width - 48)
        return lines.contains { text, font in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]))
            return CTLineGetTypographicBounds(line, nil, nil, nil) > room
        }
    }

    /// A dark card: the song's title small at the top, the line being sung large and the next line under it, centred.
    private static func draw(_ frame: Frame, in context: CGContext, size: CGSize) {
        let appearance = frame.appearance
        let face = MusicLyricsFace(rawValue: appearance.font) ?? .standard
        let scale = CGFloat(min(appearance.scale, 1.3))
        context.setFillColor(CGColor(red: 0.06, green: 0.07, blue: 0.1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        func cg(_ color: MusicLyricsColor?, _ fallback: CGColor) -> CGColor {
            color.map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) } ?? fallback
        }
        let white = CGColor(gray: 1, alpha: 1)
        var lines: [(String, CTFont, CGColor)] = []
        if !frame.title.isEmpty, frame.content.index != nil {
            lines.append((frame.title, face.boldFont(size: 24), CGColor(gray: 1, alpha: 0.45)))
        }
        lines.append((frame.content.current, face.boldFont(size: 50 * scale), cg(appearance.highlightColor ?? appearance.sungColor, white)))
        if let next = frame.content.next, !next.isEmpty {
            lines.append((next, face.boldFont(size: 36 * scale), cg(appearance.upcomingColor, CGColor(gray: 1, alpha: 0.6))))
        }
        // The whole line, never cut with an ellipsis: one too wide for the card scrolls across it
        // (#9434), clipped to the card's margins.
        let shaped = lines.map { text, font, color -> CTLine in
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ])
            return CTLineCreateWithAttributedString(string)
        }
        let gap: CGFloat = 14 * CGFloat(appearance.lineSpacing)
        let heights = shaped.map { line -> (ascent: CGFloat, descent: CGFloat) in
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            return (ascent, descent)
        }
        let total = heights.reduce(0) { $0 + $1.ascent + $1.descent } + gap * CGFloat(max(0, shaped.count - 1))
        var top = (size.height + total) / 2
        for (line, height) in zip(shaped, heights) {
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let room = size.width - 48
            let overflow = max(0, width - room)
            // Hold, scroll until the end shows, hold, and start again.
            let speed: CGFloat = 90, hold: CGFloat = 1.2
            let cycle = hold + overflow / speed + hold
            let elapsed = CGFloat(frame.phase) / 10
            let at = overflow > 0 ? elapsed.truncatingRemainder(dividingBy: cycle) : 0
            let shift = min(overflow, max(0, at - hold) * speed)
            context.saveGState()
            context.clip(to: CGRect(x: 24, y: 0, width: room, height: size.height))
            context.textPosition = CGPoint(x: overflow > 0 ? 24 - shift : (size.width - width) / 2, y: top - height.ascent)
            CTLineDraw(line, context)
            context.restoreGState()
            top -= height.ascent + height.descent + gap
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
