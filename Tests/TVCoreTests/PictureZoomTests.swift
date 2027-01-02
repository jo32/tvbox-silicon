import CoreGraphics
import Testing
@testable import TVCore

/// A 2.39:1 film on an iPhone held sideways (852 x 393 points): fitted 852 x 356.8, so Fill is about 1.1 times Fit.
private let film = CGSize(width: 1920, height: 804)

/// Pinched in from Fill as far as it goes, a film a little wider than the screen comes back whole (#11864); a slight pinch changes nothing.
@Test func aFilmALittleWiderThanTheScreenIsPinchedBackToFit() {
    let screen = CGSize(width: 852, height: 393), middle = CGPoint(x: 426, y: 196)
    let fill = PictureZoom.fillScale(picture: film, in: screen), filled = PictureZoom(scale: fill)
    func rest(_ factor: CGFloat) -> PictureZoom.Rest {
        filled.pinched(by: factor, from: middle, to: middle, picture: film, in: screen).rest(after: filled, fill: fill)
    }
    #expect(rest(0.6) == .fit)
    #expect(rest(0.97) == .unchanged)
}
