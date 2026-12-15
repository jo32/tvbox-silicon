import CoreGraphics

/// What Picture in Picture shows on iPhone and iPad.
public enum PictureInPictureSource: Equatable, Sendable {
    /// AVPlayer's own layer, with the file's subtitles AVPlayer draws there. Nothing extra runs.
    case player
    /// mpv's display layer (#6602): mpv draws the file's subtitles into its frames.
    case mpv
    /// AVPlayer's frames drawn again with the subtitles and danmaku the app draws itself (#6068, #6506, #2733), which
    /// the player's layer doesn't have. The drawing runs only while the window is up.
    case overlays

    /// mpv's picture whenever mpv plays; AVPlayer's frames with overlays only when there is something AVPlayer can't
    /// draw: a subtitle the app draws (a file, an online subtitle, ASS, a second line) or danmaku on screen.
    public static func choose(mpv: Bool, appSubtitles: Bool, danmaku: Bool) -> Self {
        if mpv { return .mpv }
        return appSubtitles || danmaku ? .overlays : .player
    }
}

public enum PictureInPictureFrame {
    /// The size the overlay picture is drawn at: the video's shape, at most 1280x720 (720x1280 upright), with even
    /// sides. The window is never larger than part of the screen, so a 4K frame is scaled down once, on the GPU, before
    /// the subtitles and danmaku are drawn on it.
    public static func size(width: Int, height: Int) -> CGSize {
        guard width > 0, height > 0 else { return .zero }
        let long = Double(max(width, height)), short = Double(min(width, height))
        let scale = min(1, 1280 / long, 720 / short)
        func even(_ side: Int) -> CGFloat { CGFloat(max(2, Int((Double(side) * scale).rounded()) / 2 * 2)) }
        return CGSize(width: even(width), height: even(height))
    }

    /// Where the subtitle picture the player drew for a `canvas` (its rect `rect` there) goes in an overlay frame
    /// `size` big. The player drew it over the video fitted inside the canvas; the overlay frame is the video alone.
    public static func place(_ rect: CGRect, canvas: CGSize, in size: CGSize) -> CGRect {
        guard canvas.width > 0, canvas.height > 0, size.width > 0, size.height > 0 else { return .zero }
        let scale = min(canvas.width / size.width, canvas.height / size.height)
        let video = CGRect(x: (canvas.width - size.width * scale) / 2, y: (canvas.height - size.height * scale) / 2,
                           width: size.width * scale, height: size.height * scale)
        return CGRect(x: (rect.minX - video.minX) / scale, y: (rect.minY - video.minY) / scale,
                      width: rect.width / scale, height: rect.height / scale)
    }
}
