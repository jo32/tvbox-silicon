import AVFoundation
import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Subtitles the app draws as pictures over the video (#576 M3): an ASS/SSA file or a Matroska ASS track through
/// libass, in the picture's own rect so the script's positions land where its author put them. The player's clock
/// asks for a moment (`render`); a serial queue draws it, only when something changed, and only the part of the
/// picture the subtitles cover. Nothing runs while none is chosen.
@MainActor @Observable final class StyledSubtitles {
    /// What shows now; nil before the first frame.
    private(set) var frame: StyledSubtitleFrame?
    /// What draws them; nil while none shows.
    private(set) var source: (any StyledSubtitleSource)?
    /// The Matroska track's name, when the source is one (the item's own subtitle option shows it).
    private(set) var trackName: String?
    var isActive: Bool { source != nil }
    /// The source puts its dialogue around the picture on a larger frame (ASS, #4187); bitmaps are moved whole.
    var drawsAroundPicture: Bool { source?.drawsAroundPicture ?? false }
    /// The frame to draw in, in pixels: the picture's rect on screen. And the picture's own size, which a
    /// script's border and shadow sizes scale against.
    @ObservationIgnored private var canvas: CGSize = .zero
    @ObservationIgnored private var video: CGSize = .zero
    /// Where the picture is in the frame, in pixels: the whole frame, or part of a larger one (#4187).
    @ObservationIgnored private var picture: CGRect?
    @ObservationIgnored private var time: Int64?
    @ObservationIgnored private let queue = DispatchQueue(label: "tvbox.subtitles.styled", qos: .userInteractive)
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var generation = 0

    /// Shows `source` from the next `render`; nil puts it away.
    func show(_ source: (any StyledSubtitleSource)?, track: String? = nil) {
        generation += 1
        self.source = source
        trackName = source == nil ? nil : track
        frame = nil
        time = nil
    }

    /// What shows at `time` (microseconds of the subtitle's clock).
    func render(at time: Int64) {
        guard source != nil, time != self.time else { return }
        self.time = time
        schedule()
    }

    /// The picture is `canvas` pixels on screen now, and `video` pixels itself; or, with `picture`, the frame is
    /// `canvas` and the picture is that part of it (#4187).
    func resize(canvas: CGSize, video: CGSize, picture: CGRect? = nil) {
        let canvas = CGSize(width: canvas.width.rounded(), height: canvas.height.rounded())
        let picture = picture.map { CGRect(x: $0.minX.rounded(), y: $0.minY.rounded(), width: $0.width.rounded(), height: $0.height.rounded()) }
        guard canvas != self.canvas || video != self.video || picture != self.picture else { return }
        self.canvas = canvas
        self.video = video
        self.picture = picture
        if time != nil { schedule() }
    }

    /// One frame at a time: a request while one is drawn waits for it and then draws the latest moment.
    private func schedule() {
        guard let source, let time, canvas.width >= 2, canvas.height >= 2 else { return }
        if busy { again = true; return }
        busy = true
        let generation = generation, canvas = canvas, video = video.width > 0 && video.height > 0 ? video : canvas
        let picture = picture ?? CGRect(origin: .zero, size: canvas)
        queue.async { [weak self] in
            let drawn = source.render(at: time, size: canvas, video: video, picture: picture)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.busy = false
                    if generation == self.generation, let drawn { self.frame = drawn }
                    if self.again { self.again = false; self.schedule() }
                }
            }
        }
    }
}

/// The styled subtitles over `picture`, a rect of the parent's space, as one layer whose image is replaced only when
/// the renderer drew something new.
struct StyledSubtitleCanvas: View {
    let styled: StyledSubtitles
    let picture: CGRect
    let visible: CGRect
    let style: SubtitleStyle
    /// The picture's own size in pixels (`presentationSize`).
    let video: CGSize
    /// A secondary subtitle uses the other reading band even when an ASS script authors its own position.
    var anchorsToStyle = false
    /// The part of the picture on screen, when it is filled or zoomed past `picture` (#4187): the subtitles keep
    /// `picture`'s size and go to the same place on this part, so they are neither cropped nor enlarged.
    var shown: CGRect? = nil
    @Environment(\.displayScale) private var scale

    /// ASS draws on the part on screen itself, its dialogue out to that part's edges; anything else is drawn as on
    /// `picture` and moved there whole.
    private var around: CGRect? { anchorsToStyle || !styled.drawsAroundPicture ? nil : shown }

    var body: some View {
        let canvas = around ?? picture
        Group {
            if let frame = styled.frame, frame.fitsCanvas || anchorsToStyle {
                PGSSubtitleImage(frame: frame, style: style, picture: picture, visible: visible, shown: shown)
            } else if style.hdrEnabled || (shown != nil && around == nil), let frame = styled.frame, let image = frame.image, frame.size.width > 0, frame.size.height > 0 {
                // A native CALayer cannot be captured by drawingGroup; the HDR path uses the same authored rectangle.
                let x = canvas.width / frame.size.width, y = canvas.height / frame.size.height
                let drawn = CGRect(x: canvas.minX + frame.rect.minX * x, y: canvas.minY + frame.rect.minY * y, width: frame.rect.width * x, height: frame.rect.height * y)
                let rect = around == nil ? shown.map { StyledSubtitleFrame.move(drawn, from: picture, to: $0) } ?? drawn : drawn
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: rect.width, height: rect.height)
                    .subtitleDynamicRange(style)
                    .position(x: rect.midX, y: rect.midY)
            } else {
                StyledSubtitleLayer(frame: styled.frame)
                    .frame(width: canvas.width, height: canvas.height)
                    .position(x: canvas.midX, y: canvas.midY)
            }
        }
        .opacity(style.clamped.opacity)
        .onAppear { resize() }
        .onChange(of: picture) { resize() }
        .onChange(of: around) { resize() }
        .onChange(of: scale) { resize() }
        .onChange(of: video) { resize() }
        .allowsHitTesting(false)
    }

    private func resize() {
        guard let around else {
            styled.resize(canvas: CGSize(width: picture.width * scale, height: picture.height * scale), video: video)
            return
        }
        styled.resize(canvas: CGSize(width: around.width * scale, height: around.height * scale), video: video,
                      picture: CGRect(x: (picture.minX - around.minX) * scale, y: (picture.minY - around.minY) * scale,
                                      width: picture.width * scale, height: picture.height * scale))
    }
}

/// The decoded bitmap already contains every line, including the gap between two languages.
struct PGSSubtitleImage: View {
    let frame: StyledSubtitleFrame
    let style: SubtitleStyle
    let picture: CGRect
    let visible: CGRect
    /// The part of the picture on screen (#4187): placed as on `picture`, then moved to the same place on it.
    var shown: CGRect? = nil

    var body: some View {
        if let image = frame.image {
            let placed = frame.pgsImageRect(in: picture, visible: visible, style: style)
            let rect = shown.map { StyledSubtitleFrame.move(placed, from: picture.intersection(visible), to: $0) } ?? placed
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: rect.width, height: rect.height)
                .subtitleDynamicRange(style)
                .position(x: rect.midX, y: rect.midY)
        }
    }
}

/// A view with one layer showing a styled subtitle frame's image where the frame puts it, scaled from the pixels it was
/// drawn at to the view's points.
private struct StyledSubtitleLayer {
    let frame: StyledSubtitleFrame?

    static func place(_ frame: StyledSubtitleFrame?, in layer: CALayer, bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let frame, let image = frame.image, frame.size.width > 0, frame.size.height > 0 else {
            layer.contents = nil
            return
        }
        let x = bounds.width / frame.size.width, y = bounds.height / frame.size.height
        layer.contents = image
        layer.contentsGravity = .resize
        #if os(macOS)
        // AppKit's layers count from the bottom.
        let top = bounds.height - frame.rect.maxY * y
        #else
        let top = frame.rect.minY * y
        #endif
        layer.frame = CGRect(x: frame.rect.minX * x, y: top, width: frame.rect.width * x, height: frame.rect.height * y)
    }
}

#if os(macOS)
extension StyledSubtitleLayer: NSViewRepresentable {
    final class Host: NSView {
        let picture = CALayer()
        var frameToShow: StyledSubtitleFrame?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(picture)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); StyledSubtitleLayer.place(frameToShow, in: picture, bounds: bounds) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.frameToShow = frame
        Self.place(frame, in: view.picture, bounds: view.bounds)
    }
}
#else
extension StyledSubtitleLayer: UIViewRepresentable {
    final class Host: UIView {
        let picture = CALayer()
        var frameToShow: StyledSubtitleFrame?
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            layer.addSublayer(picture)
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() { super.layoutSubviews(); StyledSubtitleLayer.place(frameToShow, in: picture, bounds: bounds) }
    }
    func makeUIView(context: Context) -> Host { Host() }
    func updateUIView(_ view: Host, context: Context) {
        view.frameToShow = frame
        Self.place(frame, in: view.picture, bounds: view.bounds)
    }
}
#endif
