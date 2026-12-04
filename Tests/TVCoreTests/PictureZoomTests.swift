import CoreGraphics
import Testing
@testable import TVCore

/// A 2.39:1 film on an iPhone held sideways (852 x 393 points): fitted 852 x 356.8, so Fill is about 1.1 times Fit.
private let film = CGSize(width: 1920, height: 804)
private let phone = CGSize(width: 852, height: 393)

@Test func fillScaleCoversThePlayer() {
    let fill = PictureZoom.fillScale(picture: film, in: phone)
    #expect(abs(fill - 393 / (852 * 804 / 1920.0)) < 0.001)
    // The player's own shape, or a size not known yet: Fill is Fit.
    #expect(PictureZoom.fillScale(picture: CGSize(width: 852, height: 393), in: phone) == 1)
    #expect(PictureZoom.fillScale(picture: .zero, in: phone) == 1)
    // 16:9 on an upright phone: Fill is nearly 4 times Fit, and the zoom can go to twice that.
    let upright = PictureZoom.fillScale(picture: CGSize(width: 1920, height: 1080), in: CGSize(width: 393, height: 852))
    #expect(upright > 3.8 && upright < 3.9)
    #expect(PictureZoom.maximum(fill: upright) == upright * 2)
    #expect(PictureZoom.maximum(fill: 1.1) == 4)
}

@Test func aMovedPictureNeverShowsAGapPastItsEdges() {
    // Twice Fit: 1704 x 713.6 in 852 x 393, so it moves 426 across and 160.3 up or down at most.
    let moved = PictureZoom(scale: 2, offset: CGSize(width: 1000, height: -1000)).clamped(picture: film, in: phone)
    #expect(moved.offset.width == 426)
    #expect(abs(moved.offset.height + 160.275) < 0.01)
    // At Fit nothing moves: the picture is no taller than the player and as wide.
    #expect(PictureZoom(scale: 1, offset: CGSize(width: 50, height: 50)).clamped(picture: film, in: phone).offset == .zero)
}

@Test func aPinchKeepsThePointUnderTheFingers() {
    let start = PictureZoom(scale: 2)
    let finger = CGPoint(x: 600, y: 250)
    let zoomed = start.pinched(by: 1.5, from: finger, to: finger, picture: film, in: phone)
    #expect(zoomed.scale == 3)
    // The picture point under the finger: (finger - centre - offset) / scale, the same before and after.
    let before = (finger.x - 426 - start.offset.width) / start.scale, after = (finger.x - 426 - zoomed.offset.width) / zoomed.scale
    #expect(abs(before - after) < 0.001)
    // Never below Fit, never past the maximum.
    #expect(start.pinched(by: 0.1, from: finger, to: finger, picture: film, in: phone).scale == 1)
    #expect(start.pinched(by: 10, from: finger, to: finger, picture: film, in: phone).scale == 4)
}

@Test func aPinchRestsOnFitFillOrWellPastFill() {
    let fill: CGFloat = 1.5, fit = PictureZoom(scale: 1), filled = PictureZoom(scale: fill)
    // The quick pinch, as before: out from Fit to Fill, in from Fill to Fit; a tiny one changes nothing.
    #expect(PictureZoom(scale: 1.3).rest(after: fit, fill: fill) == .fill)
    #expect(PictureZoom(scale: 1.6).rest(after: fit, fill: fill) == .fill)
    #expect(PictureZoom(scale: 1.3).rest(after: filled, fill: fill) == .fit)
    #expect(PictureZoom(scale: 1.05).rest(after: fit, fill: fill) == .unchanged)
    #expect(PictureZoom(scale: 1.45).rest(after: filled, fill: fill) == .unchanged)
    // Well past Fill it stays; pinched in from there, it settles on Fill near it and on Fit below it.
    #expect(PictureZoom(scale: 2.5).rest(after: fit, fill: fill) == .zoomed)
    #expect(PictureZoom(scale: 2.5).rest(after: PictureZoom(scale: 3), fill: fill) == .zoomed)
    #expect(PictureZoom(scale: 1.6).rest(after: PictureZoom(scale: 3), fill: fill) == .fill)
    #expect(PictureZoom(scale: 1.2).rest(after: PictureZoom(scale: 3), fill: fill) == .fit)
}

@Test func theZoomedRectIsWhereThePictureIsOnScreen() {
    let fit = CGRect(x: 0, y: 18, width: 852, height: 357)
    let rect = PictureZoom(scale: 2, offset: CGSize(width: 100, height: -50)).rect(of: fit, in: phone)
    #expect(rect == CGRect(x: 426 + 100 - 852, y: 196.5 - 50 - 357, width: 1704, height: 714))
    #expect(PictureZoom().rect(of: fit, in: phone) == fit)
}

@Test func aSubtitleKeepsItsPlaceOnThePartOnScreen() {
    // Fitted on an upright phone, the picture is a band in the middle; filled, the whole screen shows it (#4187).
    let fit = CGRect(x: 0, y: 315, width: 393, height: 221), screen = CGRect(x: 0, y: 0, width: 393, height: 852)
    let bottom = CGRect(x: 96.5, y: 506, width: 200, height: 30)
    #expect(StyledSubtitleFrame.move(bottom, from: fit, to: screen) == CGRect(x: 96.5, y: 822, width: 200, height: 30))
    let top = CGRect(x: 96.5, y: 315, width: 200, height: 30)
    #expect(StyledSubtitleFrame.move(top, from: fit, to: screen).minY == 0)
    // Halfway between stays halfway; at Fit nothing moves.
    let middle = CGRect(x: 96.5, y: 315 + 95.5, width: 200, height: 30)
    #expect(StyledSubtitleFrame.move(middle, from: fit, to: screen).midY == 426)
    #expect(StyledSubtitleFrame.move(bottom, from: fit, to: fit) == bottom)
}
