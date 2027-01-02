import CoreGraphics

/// The picture pinched larger and moved with a finger (#4378), over the player's Picture Size. The scale counts from
/// the whole picture fitted in the player (1 is Fit), so Fill is `fillScale`. A pinch comes to rest on Fit or Fill
/// unless it ends well past Fill: the quick pinch out to Fill and in to Fit works as it did before, and the picture
/// never rests half-cropped with black bars on one side. Moved, it never shows a gap past its own edges.
public struct PictureZoom: Equatable, Sendable {
    /// Times the fitted picture's size.
    public var scale: CGFloat
    /// The picture's centre from the player's, in points.
    public var offset: CGSize

    public init(scale: CGFloat = 1, offset: CGSize = .zero) {
        self.scale = scale
        self.offset = offset
    }

    /// Where a pinch comes to rest.
    public enum Rest: Equatable, Sendable {
        /// Hardly pinched: back to where it began.
        case unchanged
        case fit
        case fill
        /// Past Fill: stays as it is.
        case zoomed
    }

    /// Ended up to this far past Fill, a pinch settles on Fill; further, it stays zoomed.
    public static let fillSnap: CGFloat = 1.15

    /// The largest scale: 4 times Fit, or twice Fill when Fill alone is nearly that (an upright phone).
    public static func maximum(fill: CGFloat) -> CGFloat { max(4, fill * 2) }

    /// The picture's size fitted inside `area`; the whole area while the picture's own size is unknown.
    public static func fitted(_ picture: CGSize, in area: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0, area.width > 0, area.height > 0 else { return area }
        let ratio = min(area.width / picture.width, area.height / picture.height)
        return CGSize(width: picture.width * ratio, height: picture.height * ratio)
    }

    /// How many times Fit's size the picture is when it fills `area` (cropped): 1 when it has the area's shape.
    public static func fillScale(picture: CGSize, in area: CGSize) -> CGFloat {
        let fit = fitted(picture, in: area)
        guard fit.width > 0, fit.height > 0 else { return 1 }
        return max(1, area.width / fit.width, area.height / fit.height)
    }

    /// Where the fitted picture `fit` is on screen zoomed, in a player `area` big: scaled about the player's centre and
    /// moved by `offset`, as the picture's view is.
    public func rect(of fit: CGRect, in area: CGSize) -> CGRect {
        let size = CGSize(width: fit.width * scale, height: fit.height * scale)
        return CGRect(x: area.width / 2 + offset.width - size.width / 2, y: area.height / 2 + offset.height - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// Kept inside the picture's edges: along a side where the zoomed picture is longer than the player it moves only
    /// as far as its edge, and along a shorter side it stays centred.
    public func clamped(picture: CGSize, in area: CGSize) -> PictureZoom {
        let fit = Self.fitted(picture, in: area)
        let spare = CGSize(width: max(0, (fit.width * scale - area.width) / 2), height: max(0, (fit.height * scale - area.height) / 2))
        return PictureZoom(scale: scale, offset: CGSize(width: min(max(offset.width, -spare.width), spare.width),
                                                        height: min(max(offset.height, -spare.height), spare.height)))
    }

    /// Pinched `by` from this zoom: the point of the picture first under the fingers (`from`, in the player's
    /// coordinates) stays under them as they move (`to`), the scale kept between Fit and `maximum`.
    public func pinched(by factor: CGFloat, from: CGPoint, to: CGPoint, picture: CGSize, in area: CGSize) -> PictureZoom {
        let fill = Self.fillScale(picture: picture, in: area)
        let scale = min(max(1, self.scale * factor), Self.maximum(fill: fill))
        let ratio = scale / max(self.scale, 0.01)
        let centre = CGPoint(x: area.width / 2, y: area.height / 2)
        let offset = CGSize(width: to.x - centre.x - (from.x - centre.x - self.offset.width) * ratio,
                            height: to.y - centre.y - (from.y - centre.y - self.offset.height) * ratio)
        return PictureZoom(scale: scale, offset: offset).clamped(picture: picture, in: area)
    }

    /// Where a pinch that began at `start` and ended here comes to rest, with Fill at `fill`.
    public func rest(after start: PictureZoom, fill: CGFloat) -> Rest {
        let fill = max(1, fill)
        if scale > fill * Self.fillSnap { return .zoomed }
        let ratio = scale / max(start.scale, 0.01)
        // Pinched in as far as it goes: the whole picture. A film a little wider than the screen fills it at 1.1 or less, so
        // the way from Fill to Fit was always under the tenth below and the picture never came back (#11864).
        if scale <= 1.001, start.scale > 1.001 { return .fit }
        // From Fit or Fill, under a tenth either way changes nothing, as before (#4378).
        if start.scale <= fill * Self.fillSnap, abs(ratio - 1) <= 0.1 { return .unchanged }
        // Pinched in below Fill: the whole picture again. Out, or in to about Fill: Fill.
        return ratio < 1 && scale < fill * 0.97 ? .fit : .fill
    }
}
