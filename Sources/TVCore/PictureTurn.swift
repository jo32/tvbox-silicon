import CoreGraphics

/// The picture turned by hand in the Mac player (#1912), for a video filmed or packed sideways. For this playing only.
public enum PictureTurn: Int, CaseIterable, Sendable {
    case none, right, half, left

    /// A quarter turn clockwise from here; upright again after four.
    public var next: PictureTurn { PictureTurn(rawValue: (rawValue + 1) % 4) ?? .none }
    /// On its side, the picture's width goes along the window's height.
    public var sideways: Bool { self == .right || self == .left }
    /// The space the unturned picture is laid out in, to fit `size` once turned.
    public func area(in size: CGSize) -> CGSize { sideways ? CGSize(width: size.height, height: size.width) : size }
    /// The angle for a layer whose y axis points up, as the Mac's do: clockwise is negative there.
    public var angle: CGFloat { -CGFloat(rawValue) * .pi / 2 }
}
