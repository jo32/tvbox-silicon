import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Menu pictures in the Kubai line style (owner, 12-14): the app's ⋯, context and pull-down menus use Kubai line
/// icons instead of SF Symbols, the same family as the Kubai icons on the Sources page and in Settings.
///
/// Call sites keep naming the SF Symbol they always used (`Label(title, menuIcon: "trash")`), so this one table
/// decides the look: a name listed here draws the Kubai symbol `m-<kubai name>`, anything else stays the SF
/// Symbol. The `m-` assets (App/Assets.xcassets/KubaiMenu) are custom symbols drawn from the `kubai-icons` line
/// set (MIT, see ThirdPartyNotices.txt), so UIKit and AppKit size, tint and align them like system symbols in
/// menus; a plain picture would be drawn at its own size. Symbols without a fitting Kubai icon (Play Next,
/// Add to Up Next, unfavourite, unlock, ...) are left out on purpose and stay SF.
enum MenuIcon {
    static let kubai: [String: String] = [
        // The app's sections, in the More tab's shortcut menu (#6509).
        "play.rectangle.fill": "rectangle-horizontal-play",
        "safari.fill": "compass",
        "book.fill": "book-open-text",
        "text.book.closed.fill": "book",
        "dot.radiowaves.up.forward": "rss",
        "square.grid.2x2.fill": "layout-grid",
        "folder.fill": "folder",
        "heart.fill": "heart",
        "megaphone.fill": "megaphone",
        "gift.fill": "gift",
        "airplay.video": "airplay",
        "film.stack": "film",
        "antenna.radiowaves.left.and.right": "radio-tower",
        "arrow.clockwise": "rotate-cw",
        "arrow.triangle.2.circlepath": "rotate-cw",
        "arrow.counterclockwise": "rotate-ccw",
        "arrow.down": "arrow-down",
        "arrow.left.arrow.right": "arrow-left-right",
        "pip.enter": "picture-in-picture",
        "arrow.down.circle": "circle-arrow-down",
        "arrow.down.circle.fill": "circle-arrow-down",
        "arrow.down.circle.dotted": "download",
        "arrow.down.to.line": "arrow-down-to-line",
        "arrow.down.to.line.compact": "arrow-down-to-line",
        "arrow.left": "arrow-left",
        "arrow.left.and.right": "move-horizontal",
        "arrow.left.to.line.compact": "arrow-left-to-line",
        "arrow.right": "arrow-right",
        "arrow.right.to.line": "arrow-right-to-line",
        "arrow.right.to.line.compact": "arrow-right-to-line",
        "arrow.triangle.branch": "split",
        "arrow.up": "arrow-up",
        "arrow.up.and.down": "move-vertical",
        "arrow.up.arrow.down": "arrow-up-down",
        "arrow.up.left.and.arrow.down.right": "expand",
        "arrow.up.to.line": "arrow-up-to-line",
        "arrowshape.turn.up.right": "forward",
        "aspectratio": "fullscreen",
        "battery.75percent": "battery-medium",
        "bell": "bell",
        "book": "book",
        "book.closed": "book",
        "book.pages": "book-open-text",
        "bookmark": "bookmark",
        "bookmark.slash": "bookmark-off",
        "books.vertical": "library",
        "calendar": "calendar",
        "calendar.badge.minus": "calendar-minus",
        "camera": "camera",
        "captions.bubble": "subtitles",
        "character": "letters",
        "checklist": "list-checks",
        "checkmark": "check",
        "checkmark.circle": "circle-check",
        "circle": "circle",
        "circle.dashed": "circle-dashed",
        "circle.lefthalf.filled": "contrast",
        "clock": "clock",
        "clock.arrow.2.circlepath": "history",
        "clock.arrow.circlepath": "history",
        "cpu": "cpu",
        "crop": "crop",
        "doc.on.doc": "copy",
        "doc.text": "file-text",
        "doc.text.fill": "file-text",
        "dot.radiowaves.left.and.right": "radio",
        "equal.circle": "equal",
        "eye": "eye",
        "eye.slash": "eye-off",
        "film": "film",
        "flag": "flag",
        "folder": "folder",
        "folder.badge.minus": "folder-minus",
        "folder.badge.plus": "folder-plus",
        "forward.end": "skip-forward",
        "gearshape": "settings",
        "globe": "globe",
        "heart": "heart",
        "info.circle": "info",
        "internaldrive": "hard-drive",
        "line.3.horizontal.decrease": "filter",
        "link": "link",
        "list.bullet": "list",
        "list.bullet.rectangle": "layout-list",
        "list.number": "list-ordered",
        "lock.fill": "lock",
        "magnifyingglass": "search",
        "mic.slash": "mic-off",
        "minus.circle": "circle-minus",
        "moon.zzz": "moon-star",
        "moon.zzz.fill": "moon-star",
        "music.mic": "mic",
        "music.note": "music",
        "music.note.list": "playlist",
        "music.note.tv": "tv",
        "paintpalette": "palette",
        "paperplane": "send",
        "pause.fill": "pause",
        "pencil": "pencil",
        "percent": "percent",
        "person.crop.circle.badge.plus": "user-round-plus",
        // Watch Together, and who is in the room.
        "person.2": "users",
        "crown": "crown",
        "person.badge.minus": "user-round-minus",
        "photo": "image",
        "pin": "pin",
        "play.fill": "play",
        "play.rectangle": "rectangle-horizontal-play",
        "plus": "plus",
        "point.3.connected.trianglepath.dotted": "waypoints",
        "quote.bubble": "message-square-quote",
        "repeat": "repeat",
        "repeat.1": "repeat-1",
        "rectangle.center.inset.filled": "scaling",
        "rectangle.fill": "rectangle-horizontal",
        "rectangle.portrait": "rectangle-vertical",
        "rectangle.portrait.and.arrow.right": "log-out",
        "rectangle.split.2x1": "columns-2",
        "rectangle.stack.badge.minus": "layers-minus",
        "rectangle.tophalf.inset.filled": "layout-panel-top",
        "server.rack": "server",
        "shuffle": "shuffle",
        "slider.horizontal.3": "sliders",
        "slider.vertical.3": "sliders-vertical",
        "sparkles": "sparkles",
        "speaker.wave.2": "volume-2",
        "speaker.wave.2.fill": "volume-2",
        "speedometer": "gauge",
        "square.and.arrow.down": "arrow-down-to-line",
        "square.and.arrow.up": "share",
        "square.and.pencil": "square-pen",
        "square.grid.2x2": "layout-grid",
        "square.grid.3x3": "grid-3x3",
        "square.grid.4x3.fill": "grid-3x3",
        "rectangle.grid.1x2": "rectangle-horizontal",
        "square.stack": "layers",
        "square.stack.3d.down.right": "layers",
        "star": "star",
        "star.slash": "star-off",
        "stop.fill": "stop",
        "sun.max": "sun",
        "tag": "tag",
        "text.badge.checkmark": "list-check",
        "text.badge.plus": "list-plus",
        "text.bubble": "message-square-text",
        "text.magnifyingglass": "text-search",
        "textformat": "type",
        "textformat.size": "text-size",
        "timer": "timer",
        "trash": "trash",
        "tv": "tv",
        "wand.and.sparkles": "wand-sparkles",
        "wand.and.stars": "wand-sparkles",
        "waveform": "audio-waveform",
        "xmark": "x",
    ]

    /// Edit Watch Now's toolbar button (#8204).
    static var editWatchNow: Image { toolbarImage("slider.horizontal.3") }

    /// A toolbar button's picture. On the Mac, SwiftUI draws a custom symbol named by `Image(_:)` as nothing in the
    /// window's toolbar, only the button's empty glass circle (#8138, #8204; macOS 27), and macOS 15 quits the app
    /// ("requested a variant from a symbol that wasn't found in the asset catalog", #8911), while the same symbol handed
    /// over as an NSImage draws as the SF Symbols beside it do. Toolbars only: as an NSImage the symbol keeps its own
    /// size instead of following `.font`, which pictures in a page rely on. Before macOS 26 the SF Symbol itself: a page
    /// whose bar had one of these pictures still quit there (History, and Douban's lists in Discover, #11639).
    static func toolbarImage(_ symbol: String) -> Image {
        #if os(macOS)
        guard #available(macOS 26, *) else { return Image(systemName: symbol) }
        if let name = kubai[symbol], let image = NSImage(named: "m-" + name) { return Image(nsImage: image) }
        #endif
        return image(symbol)
    }

    /// The Kubai symbol for an SF Symbol name, or the SF Symbol itself when Kubai has no fitting icon.
    static func image(_ symbol: String) -> Image {
        guard let name = kubai[symbol] else { return Image(systemName: symbol) }
        #if canImport(UIKit)
        // Through the UIImage: SwiftUI drops a custom symbol named by `Image(_:)` from menus it hands to UIKit as a
        // bar button's menu (a toolbar `Menu`, such as the RSS page's More), so those items showed no icon at all,
        // while SF Symbols and the same symbol as a UIImage show (iOS 17 and 27).
        if let image = UIImage(named: "m-" + name) { return Image(uiImage: image.withRenderingMode(.alwaysTemplate)) }
        #endif
        return Image("m-" + name)
    }

    /// The Kubai symbol for a button on a page, sized by the button's `.font` as the SF Symbols beside it are. `image(_:)`
    /// goes through a UIImage, which keeps the symbol's own size: on Apple TV it drew at half the size of the words.
    static func pageImage(_ symbol: String) -> Image {
        kubai[symbol].map { Image("m-" + $0) } ?? Image(systemName: symbol)
    }

    #if canImport(UIKit)
    /// The same for UIKit menus (UIAction / UIMenu images, e.g. the player's menus).
    static func uiImage(_ symbol: String) -> UIImage? {
        if let name = kubai[symbol], let image = UIImage(named: "m-" + name) { return image }
        return UIImage(systemName: symbol)
    }
    #endif
}

extension Label where Title == Text, Icon == Image {
    /// A menu item's label: `menuIcon` is the SF Symbol name; ``MenuIcon`` draws its Kubai counterpart.
    init(_ titleKey: LocalizedStringKey, menuIcon symbol: String) {
        self.init { Text(titleKey) } icon: { MenuIcon.image(symbol) }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, menuIcon symbol: String) {
        self.init { Text(title) } icon: { MenuIcon.image(symbol) }
    }

    /// The label of a button or menu that sits in a page's toolbar itself (`MenuIcon.toolbarImage`), not of an item
    /// inside such a menu.
    init<S: StringProtocol>(_ title: S, toolbarIcon symbol: String) {
        self.init { Text(title) } icon: { MenuIcon.toolbarImage(symbol) }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    init<S: StringProtocol>(_ title: S, menuIcon symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, menuIcon: symbol) }
    }
}

extension Menu where Label == SwiftUI.Label<Text, Image> {
    init<S: StringProtocol>(_ title: S, menuIcon symbol: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(title, menuIcon: symbol) }
    }
}

extension Toggle where Label == SwiftUI.Label<Text, Image> {
    init<S: StringProtocol>(_ title: S, menuIcon symbol: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { SwiftUI.Label(title, menuIcon: symbol) }
    }
}

extension Picker where Label == SwiftUI.Label<Text, Image> {
    init<S: StringProtocol>(_ title: S, menuIcon symbol: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { SwiftUI.Label(title, menuIcon: symbol) }
    }
}
