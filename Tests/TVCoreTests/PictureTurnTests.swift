import CoreGraphics
import Testing
@testable import TVCore

@Test func pictureTurnsAQuarterAtATimeAndComesBack() {
    #expect(PictureTurn.none.next == .right)
    #expect(PictureTurn.allCases.reduce(PictureTurn.none) { turn, _ in turn.next } == .none)
    #expect(PictureTurn.none.angle == 0)
    #expect(PictureTurn.right.angle < 0)
}

@Test func sidewaysPictureIsLaidOutInTheTurnedSpace() {
    let window = CGSize(width: 1600, height: 900)
    #expect(PictureTurn.none.area(in: window) == window)
    #expect(PictureTurn.half.area(in: window) == window)
    #expect(PictureTurn.right.area(in: window) == CGSize(width: 900, height: 1600))
    #expect(PictureTurn.left.area(in: window) == CGSize(width: 900, height: 1600))
}
