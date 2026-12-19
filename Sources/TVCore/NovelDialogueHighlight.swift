import Foundation
import CoreGraphics

/// Central configuration and detection rules for dialogue highlighting in the novel reader.
///
/// Dialogue is quoted text in a chapter's body (“…”, "…", 「…」 and the other pairs below). The rules here are the
/// single source of truth shared by the paged (TextKit) and scroll (SwiftUI Text) readers: which character pairs
/// open and close dialogue, the palette and its interpolation, and the persisted switches. Colour is applied as an
/// attribute on the existing attributed text, so not one character, break or paragraph of the chapter is changed.
public enum NovelDialogueHighlight {

    /// How a dialogue span is coloured.
    public enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        /// The whole span uses the first colour.
        case single
        /// The span runs through the colours from left to right.
        case gradient

        public var id: String { rawValue }
    }

    /// The switches and palette in one value, so the typesetter's style can carry (and hash) them.
    public struct Style: Hashable, Sendable {
        public var enabled: Bool
        public var mode: Mode
        public var colors: [String]
        public init(enabled: Bool, mode: Mode, colors: [String]) {
            self.enabled = enabled; self.mode = mode; self.colors = colors
        }
        /// What the reader's settings say now.
        public static var current: Style { Style(enabled: NovelDialogueHighlight.enabled, mode: NovelDialogueHighlight.mode, colors: NovelDialogueHighlight.colors) }
    }

    /// Quoted dialogue pairs, outermost first. An opening mark must be closed by its partner on the same paragraph
    /// before the span is highlighted, so an unmatched quote never colours the rest of a chapter.
    /// Kept here so another language's quotes are one line to add.
    public static let pairs: [(open: Character, close: Character)] = [
        ("\u{201C}", "\u{201D}"),   // “ ”
        ("\u{2018}", "\u{2019}"),   // ‘ ’
        ("\u{300C}", "\u{300D}"),   // 「 」
        ("\u{300E}", "\u{300F}"),   // 『 』
        ("\"", "\""),               // ASCII double
    ]

    public static let defaultColors: [String] = ["#E4548B", "#9B4FD3", "#4A63D8", "#149E94"]
    public static let minColors = 1
    public static let maxColors = 8

    private static let enabledKey = "novel.dialogueHighlight.enabled"
    private static let modeKey = "novel.dialogueHighlight.mode"
    private static let colorsKey = "novel.dialogueHighlight.colors"

    public static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    public static var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .gradient }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    public static var colors: [String] {
        get {
            guard let saved = UserDefaults.standard.stringArray(forKey: colorsKey), !saved.isEmpty else { return defaultColors }
            let valid = Array(saved.filter { rgb($0) != nil }.prefix(maxColors))
            return valid.isEmpty ? defaultColors : valid
        }
        set {
            let valid = Array(newValue.filter { rgb($0) != nil }.prefix(maxColors))
            UserDefaults.standard.set(valid.isEmpty ? defaultColors : valid, forKey: colorsKey)
        }
    }

    // MARK: - Detection

    /// Character-offset ranges of quoted dialogue in `text`, including the opening and closing marks.
    /// Ranges are `NSRange` (UTF-16) so they drop straight into `NSAttributedString` attributes; ranges never
    /// cross a newline, keeping each paragraph's quotes independent. Nested pairs of a different kind are allowed.
    public static func ranges(in text: NSString) -> [NSRange] {
        let length = text.length
        guard length > 1 else { return [] }
        var result: [NSRange] = []
        var i = 0
        while i < length {
            let ch = UInt32(text.character(at: i))
            if ch == 0x0A { i += 1; continue }               // paragraph break ends the current line
            guard let open = pairs.first(where: { $0.open.unicodeScalars.first?.value == ch }) else { i += 1; continue }
            // Look for the matching close before the line ends. A second, identical opening mark before a close
            // raises the depth (for the symmetric ASCII pair) so quoted quotes nest instead of ending early.
            var depth = 1
            var j = i + 1
            var closeAt: Int? = nil
            while j < length {
                let c = UInt32(text.character(at: j))
                if c == 0x0A { break }
                if c == open.open.unicodeScalars.first?.value, open.open != open.close {
                    depth += 1
                } else if c == open.close.unicodeScalars.first?.value {
                    depth -= 1
                    if depth == 0 { closeAt = j; break }
                }
                j += 1
            }
            if let end = closeAt, end > i + 1 {
                result.append(NSRange(location: i, length: end - i + 1))
                i = end + 1
            } else {
                i += 1
            }
        }
        return result
    }

    // MARK: - Colour

    /// Parses `#RRGGBB` into components in 0…1.
    public static func rgb(_ hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard digits.count == 6, digits.allSatisfy({ $0.isHexDigit }), let value = UInt32(digits, radix: 16) else { return nil }
        return (CGFloat((value >> 16) & 0xFF) / 255, CGFloat((value >> 8) & 0xFF) / 255, CGFloat(value & 0xFF) / 255)
    }

    /// Colour at position `fraction` (0…1) through the palette, linearly interpolated between neighbouring
    /// colours. One colour returns itself. Used by both readers so the gradient is identical everywhere.
    public static func color(at fraction: Double, palette: [String]) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        let stops = palette.compactMap(rgb)
        guard let first = stops.first else { return nil }
        if stops.count == 1 { return first }
        let clamped = min(max(fraction, 0), 1)
        let scaled = clamped * Double(stops.count - 1)
        let index = min(Int(scaled), stops.count - 2)
        let amount = scaled - Double(index)
        // The segment being crossed starts at stops[index]: starting every segment from the first
        // colour jumped back toward it at each boundary of a palette of three or more.
        let start = stops[index], second = stops[index + 1]
        return (start.r + (second.r - start.r) * amount,
                start.g + (second.g - start.g) * amount,
                start.b + (second.b - start.b) * amount)
    }
}
