import CoreGraphics

/// Which way a video's picture stands as it is shown, for which way an iPhone's full screen turns: a picture wider
/// than tall turns the phone sideways, a taller one (a short drama, #3805, #3806) fills the screen upright.
public enum PictureShape {
    /// The picture's size as shown: its stored size turned by its track's transform. A portrait picture can be
    /// stored on its side (1920×1080) with a quarter turn, which only the transform tells.
    public static func shown(natural: CGSize, transform: CGAffineTransform) -> CGSize {
        let turned = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(turned.width), height: abs(turned.height))
    }

    /// Whether a picture this size is shown sideways (a square one too, as before); nil while its size is unknown.
    public static func landscape(_ size: CGSize) -> Bool? {
        guard size.width > 0, size.height > 0 else { return nil }
        return size.width >= size.height
    }

    /// The shape from the track's turned size when it is known (a file's), else from the size the player reports
    /// (`AVPlayerItem.presentationSize`, the only one an HLS stream has).
    public static func landscape(track: CGSize?, presented: CGSize) -> Bool? {
        track.flatMap { landscape($0) } ?? landscape(presented)
    }
}
