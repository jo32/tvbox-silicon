import Foundation

/// Settings › Playback › Loading Animation › Reveal: what is saved under `player.loadingReveal`, read once here so the
/// player, Settings and the assistant agree on it.
///
/// Empty follows the pattern (each pattern names its own reveal). One of the nine reveals' names picks that one. Off
/// (#8659) keeps the dots up while the video gets ready, then shows the video at once, the way Classic does: no reveal
/// at all, for anyone who likes the dots but not the video coming in through them. Anything else, such as a name from
/// a later version, follows the pattern again, so an unknown value never turns the reveal off.
public enum LoadingReveal: Equatable, Sendable {
    case matchingPattern
    case off
    /// One of the reveals, by its saved name.
    case named(String)

    public static let key = "player.loadingReveal"
    /// Off's saved value. None of the reveals is called this.
    public static let offValue = "off"

    /// The saved value, read against the reveals there are (`known`, their saved names).
    public init(stored: String?, known: [String]) {
        let value = (stored ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value == Self.offValue {
            self = .off
        } else if !value.isEmpty, known.contains(value) {
            self = .named(value)
        } else {
            self = .matchingPattern
        }
    }

    /// What to save for it.
    public var stored: String {
        switch self {
        case .matchingPattern: ""
        case .off: Self.offValue
        case .named(let name): name
        }
    }

    public var isOff: Bool { self == .off }

    /// The saved values in the order Settings lists them: Matching Pattern, the reveals, then Off.
    public static func choices(_ known: [String]) -> [String] {
        [""] + known.filter { !$0.isEmpty && $0 != offValue } + [offValue]
    }

    /// The choice after `stored`, for a remote that steps through them (Apple TV); round to the start after Off.
    public static func next(after stored: String?, known: [String]) -> String {
        let all = choices(known), now = LoadingReveal(stored: stored, known: known).stored
        return all[((all.firstIndex(of: now) ?? 0) + 1) % all.count]
    }
}
