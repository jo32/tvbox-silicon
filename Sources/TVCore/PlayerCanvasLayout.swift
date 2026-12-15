import Foundation

/// A control the viewer can place in a fixed area of the player's picture, by tapping that area and picking the
/// control from a list. The picture's geometry (title bar and seek bar) stays as it is; only the slotted areas take a
/// control. Kept here, not in the app target, so the layout and its defaults can be unit-tested without SwiftUI.
///
/// Only actions that do one thing on a single tap are offered. Menu actions (speed, quality, audio, subtitles, sleep
/// timer, settings, AirPlay) open a sheet/menu rather than performing a step; a floating button that could only open
/// another menu adds nothing over the menu it came from, so they are deliberately not offered here.
///
/// A case's raw value is what is stored: adding, removing or reordering cases never shifts another slot's control.
/// The `symbol` and `labelKey` are only for drawing the picker; `labelKey` is an existing L10n key so no new
/// translation is needed.
public enum PlayerCanvasAction: String, Codable, CaseIterable, Hashable, Sendable {
    case playPause
    case backward
    case forward
    case previous
    case next
    case backToLive
    case episodes
    case channels
    case guide
    case danmaku
    case pictureInPicture
    case saveFrame
    case rotate
    case refresh

    /// SF Symbol shown on the control and beside the action in the picker.
    public var symbol: String {
        switch self {
        case .playPause:        return "playpause.fill"
        case .backward:         return "gobackward.10"
        case .forward:          return "goforward.10"
        case .previous:         return "backward.end.fill"
        case .next:             return "forward.end.fill"
        case .backToLive:       return "dot.radiowaves.left.and.right"
        case .episodes:         return "list.bullet.rectangle"
        case .channels:         return "rectangle.grid.1x2"
        case .guide:            return "calendar.and.person"
        case .danmaku:          return "text.bubble"
        case .pictureInPicture: return "pip.enter"
        case .saveFrame:        return "camera"
        case .rotate:           return "rectangle.landscape.rotate"
        case .refresh:          return "arrow.clockwise"
        }
    }

    /// An existing L10n key, so the picker is localized in every language the app already ships.
    public var labelKey: String {
        switch self {
        case .playPause:        return "Play"
        case .backward:         return "Back 10 seconds (←)"
        case .forward:          return "Forward 10 seconds (→)"
        case .previous:         return "Previous Episode"
        case .next:             return "Next Episode"
        case .backToLive:       return "Back to Live"
        case .episodes:         return "Episodes"
        case .channels:         return "Channel List"
        case .guide:            return "Program Guide"
        case .danmaku:          return "Danmaku"
        case .pictureInPicture: return "Picture in Picture"
        case .saveFrame:        return "Save Frame"
        case .rotate:           return "Rotate to Landscape"
        case .refresh:          return "Refresh"
        }
    }
}

/// One fixed, tappable area of the picture. `x`, `y`, `width`, `height` are fractions of the picture's size (0–1),
/// so a slot keeps its place when the phone turns or the window resizes. The areas are the ones marked on the
/// player canvas: two columns of small squares down the sides, a tall strip on each side, and wide blocks near the
/// top and bottom. None of them overlap the title bar or the seek bar.
public struct PlayerCanvasSlot: Hashable, Sendable {
    public let id: Int
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(id: Int, x: Double, y: Double, width: Double, height: Double) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// The 28 slotted areas, in reading order (top to bottom, left to right). Coordinates are traced from the canvas
/// mock-up and grouped by shape: small side squares, side strips, wide bars. Kept stable: a slot's `id` is its
/// identity in a saved layout.
public enum PlayerCanvasSlots {
    public static let all: [PlayerCanvasSlot] = [
        // Wide bars just under the title / just above the seek bar.
        PlayerCanvasSlot(id: 0, x: 0.304, y: 0.004, width: 0.186, height: 0.089),
        PlayerCanvasSlot(id: 1, x: 0.624, y: 0.000, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 2, x: 0.970, y: 0.000, width: 0.030, height: 0.048),
        // Upper left stack and its column of small squares.
        PlayerCanvasSlot(id: 3, x: 0.247, y: 0.007, width: 0.052, height: 0.266),
        PlayerCanvasSlot(id: 4, x: 0.028, y: 0.025, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 5, x: 0.829, y: 0.025, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 6, x: 0.028, y: 0.087, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 7, x: 0.829, y: 0.087, width: 0.097, height: 0.048),
        // Right full-height strip.
        PlayerCanvasSlot(id: 8, x: 0.944, y: 0.106, width: 0.056, height: 0.782),
        PlayerCanvasSlot(id: 9, x: 0.028, y: 0.149, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 10, x: 0.829, y: 0.149, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 11, x: 0.028, y: 0.211, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 12, x: 0.829, y: 0.211, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 13, x: 0.028, y: 0.273, width: 0.097, height: 0.048),
        // Lower left stack and its column of small squares.
        PlayerCanvasSlot(id: 14, x: 0.028, y: 0.665, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 15, x: 0.028, y: 0.727, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 16, x: 0.819, y: 0.727, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 17, x: 0.247, y: 0.736, width: 0.052, height: 0.264),
        PlayerCanvasSlot(id: 18, x: 0.028, y: 0.789, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 19, x: 0.819, y: 0.789, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 20, x: 0.028, y: 0.852, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 21, x: 0.819, y: 0.852, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 22, x: 0.304, y: 0.908, width: 0.186, height: 0.089),
        PlayerCanvasSlot(id: 23, x: 0.028, y: 0.914, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 24, x: 0.819, y: 0.914, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 25, x: 0.624, y: 0.950, width: 0.097, height: 0.048),
        PlayerCanvasSlot(id: 26, x: 0.970, y: 0.950, width: 0.030, height: 0.048),
        // The tall strip down the left edge of the canvas.
        PlayerCanvasSlot(id: 27, x: 0.191, y: 0.000, width: 0.021, height: 0.995),
    ]

    public static let count = all.count

    public static func slot(id: Int) -> PlayerCanvasSlot? {
        all.first { $0.id == id }
    }
}

/// Which control is bound to each slot. Slots with no entry show nothing; the viewer binds one by tapping the slot
/// in Edit Layout and picking a control. Stored as JSON `Data` through `@StoredSetting`, so adding a case or a slot
/// never invalidates the saved value: unknown ids and unknown actions are simply dropped on decode.
public struct PlayerCanvasLayout: Codable, Hashable, Sendable {
    /// UserDefaults keys. Dotted keys go through `@StoredSetting` so they redraw on iOS/tvOS 17 too (#3926).
    public static let key = "player.canvas.layout"
    public static let editingKey = "player.canvas.editing"
    public static let showsKey = "player.canvas.shows"

    public var bindings: [Int: PlayerCanvasAction]

    public init(bindings: [Int: PlayerCanvasAction] = [:]) {
        self.bindings = bindings
    }

    public func action(in slot: Int) -> PlayerCanvasAction? { bindings[slot] }

    public mutating func set(_ action: PlayerCanvasAction?, in slot: Int) {
        guard PlayerCanvasSlots.slot(id: slot) != nil else { return }
        if let action { bindings[slot] = action } else { bindings.removeValue(forKey: slot) }
    }

    /// Ignores slot ids outside the canvas and action raw values that no longer exist, so a layout saved by a newer
    /// build still loads on an older one without losing the slots it does understand.
    public static func decode(_ data: Data) -> PlayerCanvasLayout? {
        guard let raw = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        var bindings: [Int: PlayerCanvasAction] = [:]
        for (key, value) in raw {
            guard let id = Int(key), PlayerCanvasSlots.slot(id: id) != nil, let action = PlayerCanvasAction(rawValue: value) else { continue }
            bindings[id] = action
        }
        return PlayerCanvasLayout(bindings: bindings)
    }

    public func encoded() -> Data? {
        guard let data = try? JSONEncoder().encode(bindings.mapKeys { String($0) }) else { return nil }
        return data
    }

    /// The layout shown before the viewer edits one: empty. The picture keeps its normal controls until a control is
    /// deliberately placed in a slot, so enabling the feature never hides anything the viewer did not move.
    public static let empty = PlayerCanvasLayout()
}

private extension Dictionary {
    func mapKeys<T: Hashable>(_ transform: (Key) -> T) -> [T: Value] {
        var result: [T: Value] = [:]
        for (key, value) in self { result[transform(key)] = value }
        return result
    }
}
