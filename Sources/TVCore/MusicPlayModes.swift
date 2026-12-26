import Foundation

/// The play-order choices used by menus and separate controls (#7890). The Now Playing mode button combines these with
/// list repeat; Repeat One used to be the repeat button's third state.
public enum MusicPlayOrder: String, CaseIterable, Sendable {
    case inOrder, shuffle, repeatOne

    /// The order a tap moves to: In Order, Shuffle, Repeat One and back. Shuffle is left out when there is nothing to
    /// shuffle (one song), Repeat One when nothing repeats (an audiobook's chapters, #3907).
    public func next(canShuffle: Bool, canRepeatOne: Bool) -> MusicPlayOrder {
        var order = self
        for _ in MusicPlayOrder.allCases {
            order = switch order {
            case .inOrder: .shuffle
            case .shuffle: .repeatOne
            case .repeatOne: .inOrder
            }
            if order == .shuffle && !canShuffle || order == .repeatOne && !canRepeatOne { continue }
            return order
        }
        return self
    }

    /// In Order draws the shuffle arrows unlit, as Music does with Shuffle off.
    public var symbol: String { self == .repeatOne ? "repeat.1" : "shuffle" }
    /// In a menu nothing is lit or unlit, so In Order and Shuffle would read as the same row (#9261):
    /// there In Order is the numbered list, as Sort By's Default already draws it.
    public var menuSymbol: String { self == .inOrder ? "list.number" : symbol }
    public var label: String {
        switch self {
        case .inOrder: L10n.text("In Order")
        case .shuffle: L10n.text("Shuffle")
        case .repeatOne: L10n.text("Repeat One")
        }
    }
}

/// The four exclusive modes shown by the Now Playing button. The menu and external controls keep their existing
/// separate play-order and repeat settings.
public enum MusicPlaybackMode: String, CaseIterable, Sendable {
    case inOrder, shuffle, repeatOne, repeatAll

    public func next(canShuffle: Bool, canRepeat: Bool) -> MusicPlaybackMode {
        var mode = self
        for _ in MusicPlaybackMode.allCases {
            mode = switch mode {
            case .inOrder: .shuffle
            case .shuffle: .repeatOne
            case .repeatOne: .repeatAll
            case .repeatAll: .inOrder
            }
            if (mode == .shuffle && !canShuffle) || ((mode == .repeatOne || mode == .repeatAll) && !canRepeat) { continue }
            return mode
        }
        return self
    }

    public var symbol: String {
        switch self {
        case .inOrder, .shuffle: "shuffle"
        case .repeatOne: "repeat.1"
        case .repeatAll: "repeat"
        }
    }

    public var label: String {
        switch self {
        case .inOrder: L10n.text("In Order")
        case .shuffle: L10n.text("Shuffle")
        case .repeatOne: L10n.text("Repeat One")
        case .repeatAll: L10n.text("Repeat All")
        }
    }

    public static func current(
        shuffled: Bool, modes: MusicPlayModes, canRepeat: Bool
    ) -> MusicPlaybackMode {
        if canRepeat && modes.repeatsOne { return .repeatOne }
        if shuffled { return .shuffle }
        if canRepeat && modes.listRepeats { return .repeatAll }
        return .inOrder
    }

    public var settings: MusicPlayModes {
        MusicPlayModes(repeatsOne: self == .repeatOne, listRepeats: self == .repeatAll)
    }
}

/// The repeat settings used by menus and separate controls (#7890): whether the song playing repeats, and whether the list
/// starts over after its last song. The Now Playing mode button writes the same persisted settings. Remembered across launches.
public struct MusicPlayModes: Equatable, Sendable {
    public var repeatsOne: Bool
    public var listRepeats: Bool

    public init(repeatsOne: Bool = false, listRepeats: Bool = false) {
        self.repeatsOne = repeatsOne; self.listRepeats = listRepeats
    }

    static let repeatOneKey = "musicRepeatOne"
    static let listRepeatKey = "musicListRepeat"
    /// The one setting before #7890: Off, All or One.
    static let oldRepeatKey = "musicRepeat"

    /// What plays when a song ends: the same song with Repeat One, else the next, and after the last the first again
    /// when the list repeats.
    public var repeatMode: MusicRepeatMode { repeatsOne ? .one : listRepeats ? .all : .off }

    /// Where Next and Previous go past the ends of the list: round to the other end only when the list repeats, also
    /// with Repeat One on (Next moves on, and the song it moves to repeats).
    public var queueRepeat: MusicRepeatMode { listRepeats ? .all : .off }

    /// A Lock Screen, Control Center or car asks for Off, All or One.
    public mutating func set(_ mode: MusicRepeatMode) {
        switch mode {
        case .one: repeatsOne = true
        case .all: repeatsOne = false; listRepeats = true
        case .off: repeatsOne = false; listRepeats = false
        }
    }

    /// The saved settings. A listener from before #7890 keeps what they had: Repeat All is the list repeating, Repeat One
    /// is the song repeating (the list then doesn't), Off is neither. Written back in the new form at once.
    public static func load(_ defaults: UserDefaults = .standard) -> MusicPlayModes {
        if defaults.object(forKey: listRepeatKey) != nil || defaults.object(forKey: repeatOneKey) != nil {
            return MusicPlayModes(repeatsOne: defaults.bool(forKey: repeatOneKey), listRepeats: defaults.bool(forKey: listRepeatKey))
        }
        let old = MusicRepeatMode(rawValue: defaults.string(forKey: oldRepeatKey) ?? "") ?? .off
        let modes = MusicPlayModes(repeatsOne: old == .one, listRepeats: old == .all)
        modes.save(defaults)
        return modes
    }

    public func save(_ defaults: UserDefaults = .standard) {
        defaults.set(repeatsOne, forKey: Self.repeatOneKey)
        defaults.set(listRepeats, forKey: Self.listRepeatKey)
        // Kept up to date for anything still reading the old key (an older build after a downgrade).
        defaults.set(repeatMode.rawValue, forKey: Self.oldRepeatKey)
    }
}
