import Foundation

/// How the player picks the next song (#7890): through the list in its order, in a random order, or the same song again.
/// One button steps through these; the other button only says whether the list starts over after its last song
/// (`MusicPlayModes.listRepeats`). Repeat One used to be the repeat button's third state.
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

    /// Each order its own glyph (#10314): In Order the numbered list, Shuffle the crossed arrows, Repeat One
    /// the repeat arrows with their 1. In Order used to draw the shuffle arrows unlit, which read as Shuffle
    /// switched off rather than as an order of its own.
    public var symbol: String {
        switch self {
        case .inOrder: "list.number"
        case .shuffle: "shuffle"
        case .repeatOne: "repeat.1"
        }
    }
    /// In a menu the same three glyphs, so a row reads as the button does (#9261, #10314).
    public var menuSymbol: String { symbol }
    public var label: String {
        switch self {
        case .inOrder: L10n.text("In Order")
        case .shuffle: L10n.text("Shuffle")
        case .repeatOne: L10n.text("Repeat One")
        }
    }
}

/// The repeat settings behind the two buttons (#7890): whether the song playing repeats, and whether the list starts over
/// after its last song. Remembered across launches.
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
