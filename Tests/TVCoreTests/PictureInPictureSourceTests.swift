import CoreGraphics
import Testing
import TVCore

@Suite("Picture in Picture source")
struct PictureInPictureSourceTests {
    @Test func mpvAlwaysShowsItsOwnPicture() {
        #expect(PictureInPictureSource.choose(mpv: true, appSubtitles: false, danmaku: false) == .mpv)
        #expect(PictureInPictureSource.choose(mpv: true, appSubtitles: true, danmaku: true) == .mpv)
    }

    @Test func overlaysOnlyWhenTheAppDrawsSomething() {
        // Nothing the player's layer lacks: the layer itself, and no drawing at all.
        #expect(PictureInPictureSource.choose(mpv: false, appSubtitles: false, danmaku: false) == .player)
        #expect(PictureInPictureSource.choose(mpv: false, appSubtitles: true, danmaku: false) == .overlays)
        #expect(PictureInPictureSource.choose(mpv: false, appSubtitles: false, danmaku: true) == .overlays)
    }

    @Test func framesAreScaledDownToTheWindowsSizeKeepingTheirShape() {
        #expect(PictureInPictureFrame.size(width: 3840, height: 2160) == CGSize(width: 1280, height: 720))
        // A wide film is held by its width, an upright clip by its height.
        #expect(PictureInPictureFrame.size(width: 3840, height: 1600) == CGSize(width: 1280, height: 532))
        #expect(PictureInPictureFrame.size(width: 1080, height: 1920) == CGSize(width: 720, height: 1280))
        // Smaller videos keep their size; odd sides are made even.
        #expect(PictureInPictureFrame.size(width: 853, height: 481) == CGSize(width: 852, height: 480))
        #expect(PictureInPictureFrame.size(width: 0, height: 720) == .zero)
    }

    @Test func styledSubtitlesKeepTheirPlaceOnThePicture() {
        // Drawn for a 2000x1000 player showing a 16:9 picture fitted between bars at the sides.
        let canvas = CGSize(width: 2000, height: 1000)
        let picture = CGSize(width: 1280, height: 720)
        // The picture spans x 111...1889 on the canvas (1777.8 wide); a line at its bottom centre.
        let rect = CGRect(x: 800, y: 900, width: 400, height: 50)
        let placed = PictureInPictureFrame.place(rect, canvas: canvas, in: picture)
        let scale = 1000.0 / 720
        #expect(abs(placed.midX - 640) < 0.5)
        #expect(abs(placed.minY - 900 / scale) < 0.5)
        #expect(abs(placed.width - 400 / scale) < 0.5)
        #expect(PictureInPictureFrame.place(rect, canvas: .zero, in: picture) == .zero)
    }
}
