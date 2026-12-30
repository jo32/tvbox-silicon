import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The players' pictures in the Kubai line style (owner, 12-29): the buttons over the video on iPhone, iPad and Mac, and
/// the Apple TV's transport bar, the same family as the menus (``MenuIcon``) and Settings.
///
/// Call sites keep naming the SF Symbol. The `p-` assets (App/Assets.xcassets/KubaiPlayer) are the Kubai lines at a
/// heavier stroke than the menus' `m-` ones, to read over a picture, and solid ones: play, pause and the steps, and
/// whatever is on (a liked channel, showing subtitles). A symbol without a fitting Kubai icon stays SF: the skips with
/// their seconds, Rotate, AirPlay.
enum PlayerIcon {
    static let kubai: [String: String] = [
        "play.fill": "play-solid",
        "pause.fill": "pause-solid",
        "forward.end.fill": "skip-forward-solid",
        "backward.end.fill": "skip-back-solid",
        "forward.fill": "fast-forward",
        "text.bubble": "message-square-text",
        // Not an SF Symbol: the comments hidden (`DanmakuPreference.symbol(shown:)`).
        "text.bubble.off": "danmaku-off",
        "captions.bubble": "subtitles",
        "captions.bubble.fill": "subtitles-solid",
        "heart": "heart",
        "heart.fill": "heart-solid",
        "gearshape": "settings",
        "gearshape.fill": "settings-solid",
        "slider.horizontal.3": "sliders",
        "pip.enter": "picture-in-picture",
        "pip.exit": "picture-in-picture-solid",
        "aspectratio": "fullscreen",
        "rectangle.center.inset.filled": "scaling",
        "arrow.left.and.right": "move-horizontal",
        "arrow.up.left.and.arrow.down.right": "expand",
        "arrow.down.right.and.arrow.up.left": "shrink",
        "arrow.triangle.branch": "split",
        "arrow.right.to.line": "arrow-right-to-line",
        "speaker.slash.fill": "volume-x",
        "speaker.wave.1.fill": "volume-1",
        "speaker.wave.2": "volume-2",
        "speaker.wave.2.fill": "volume-2",
        "speaker.wave.3.fill": "volume",
        "sun.max.fill": "sun",
        "camera": "camera",
        "headphones": "headphones",
        "chevron.backward": "chevron-left",
        "xmark": "x",
        "lock.fill": "lock-solid",
        "lock.open.fill": "lock-open",
        // Episodes, Channel List, Program Guide, Back to Live.
        "rectangle.stack": "list-video",
        "list.bullet.rectangle": "layout-list",
        "calendar": "calendar",
        "dot.radiowaves.left.and.right": "radio-tower",
        "clock.arrow.circlepath": "history",
        "sparkles.tv": "hd",
        "gauge.with.dots.needle.67percent": "gauge",
        "speedometer": "gauge",
        "wand.and.sparkles": "wand-sparkles",
        "ellipsis.circle": "circle-ellipsis",
        "doc.text": "file-text",
        "doc.text.fill": "file-text-solid",
        "person.2.fill": "users",
        "arrow.up.arrow.down": "arrow-up-down",
        "photo": "image",
        "photo.fill": "image",
        "square.grid.2x2": "layout-grid",
        "list.bullet": "list",
    ]

    /// Sized by `.font`, as the SF Symbols beside it are.
    static func image(_ symbol: String) -> Image {
        kubai[symbol].map { Image("p-" + $0) } ?? Image(systemName: symbol)
    }

    #if canImport(UIKit)
    static func uiImage(_ symbol: String, withConfiguration configuration: UIImage.Configuration? = nil) -> UIImage? {
        if let name = kubai[symbol], let image = UIImage(named: "p-" + name, in: nil, with: configuration) { return image }
        return UIImage(systemName: symbol, withConfiguration: configuration)
    }
    #endif
}
