import Foundation

/// A colour the listener picked for the lyrics, kept as `#RRGGBBAA`.
public struct MusicLyricsColor: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
        self.red = clamp(red); self.green = clamp(green); self.blue = clamp(blue); self.alpha = clamp(alpha)
    }

    /// `#RGB`, `#RRGGBB` or `#RRGGBBAA`, with or without the `#`; nil for anything else.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        if text.count == 6 { text += "FF" }
        guard text.count == 8, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double(value >> 24 & 0xFF) / 255, green: Double(value >> 16 & 0xFF) / 255,
                  blue: Double(value >> 8 & 0xFF) / 255, alpha: Double(value & 0xFF) / 255)
    }

    public var hex: String {
        func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
        return String(format: "#%02X%02X%02X%02X", byte(red), byte(green), byte(blue), byte(alpha))
    }

    /// Choices for a screen without a colour well (Apple TV), and quick picks elsewhere.
    public static let presets: [MusicLyricsColor] = [
        "#FFFFFFFF", "#FFD60AFF", "#FF9F0AFF", "#FF6FA8FF", "#FF453AFF", "#BF5AF2FF", "#64D2FFFF", "#30D158FF", "#8E8E93FF", "#1C1C1EFF",
    ].compactMap(MusicLyricsColor.init(hex:))
}

/// How lyrics look in every player style (#4604, #5176): the face, the size, the colours of the line being sung, of the
/// other lines and of the word-by-word sweep, the room between lines, and whether one- and two-line views show the next
/// line (#4848). Every value left at its default keeps each style's own look; a colour that is nil is the style's own.
public struct MusicLyricsAppearance: Equatable, Sendable {
    public static let fontKey = "musicLyricsFont"
    /// The text size setting from #2888 (a scale of each view's own sizes), kept under its old key.
    public static let scaleKey = "lyricsFontSize"
    public static let spacingKey = "musicLyricsLineSpacing"
    public static let sungColorKey = "musicLyricsSungColor"
    public static let upcomingColorKey = "musicLyricsUpcomingColor"
    public static let highlightColorKey = "musicLyricsHighlightColor"
    public static let nextLineKey = "musicLyricsNextLine"
    public static let blurKey = "musicLyricsBlurStrength"
    public static let weightKey = "musicLyricsWeight"
    public static let alignmentKey = "musicLyricsAlignment"
    public static var keys: [String] { [fontKey, scaleKey, spacingKey, sungColorKey, upcomingColorKey, highlightColorKey, nextLineKey, blurKey, weightKey, alignmentKey] }

    public static let standardScale = 1.0
    public static let standardBlurStrength = 1.0
    public static let scales = [0.7, 0.8, 0.9, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0]
    public static let spacings = [0.6, 0.8, 1.0, 1.25, 1.5, 2.0]
    /// Lyrics Blur runs from Off to twice the original strength, in quarter steps.
    public static let blurStrengths = 0.0...2.0
    public static let blurStep = 0.25

    /// A `MusicLyricsFace` raw value; empty for the style's own face.
    public var font: String
    public var scale: Double
    /// A multiple of each view's own room between lines.
    public var lineSpacing: Double
    public var sungColor: MusicLyricsColor?
    public var upcomingColor: MusicLyricsColor?
    /// The words already sung in a word-timed line, and the sweep across the word being sung; nil follows the sung colour.
    public var highlightColor: MusicLyricsColor?
    public var showsNextLine: Bool
    /// The spring lyrics' blur as a multiple of their original strength; zero leaves every line unblurred.
    public var blurStrength: Double
    /// A font weight the listener picked (#10038): "light", "regular", "medium", "semibold" or "bold";
    /// empty keeps each style's own weights.
    public var weight: String
    /// Where lines sit (#10038): "leading", "center" or "trailing"; empty keeps each style's own side
    /// (and a second singer's trailing side, where that is on).
    public var alignment: String
    public static let weights = ["light", "regular", "medium", "semibold", "bold"]
    public static let alignments = ["leading", "center", "trailing"]

    public init(font: String = "", scale: Double = Self.standardScale, lineSpacing: Double = 1, sungColor: MusicLyricsColor? = nil,
                upcomingColor: MusicLyricsColor? = nil, highlightColor: MusicLyricsColor? = nil, showsNextLine: Bool = false,
                blurStrength: Double = Self.standardBlurStrength, weight: String = "", alignment: String = "") {
        self.font = font
        self.scale = Self.clamped(scale, 0.5...2.5, fallback: Self.standardScale)
        self.lineSpacing = Self.clamped(lineSpacing, 0.3...3, fallback: 1)
        self.sungColor = sungColor
        self.upcomingColor = upcomingColor
        self.highlightColor = highlightColor
        self.showsNextLine = showsNextLine
        self.blurStrength = Self.clamped(blurStrength, Self.blurStrengths, fallback: Self.standardBlurStrength)
        self.weight = Self.weights.contains(weight) ? weight : ""
        self.alignment = Self.alignments.contains(alignment) ? alignment : ""
    }

    public static let standard = MusicLyricsAppearance()
    public var isStandard: Bool { self == .standard }
    /// Only the colours and face are the style's own; size and spacing may still differ.
    public var hasCustomColors: Bool { sungColor != nil || upcomingColor != nil || highlightColor != nil }

    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        func color(_ key: String) -> MusicLyricsColor? { defaults.string(forKey: key).flatMap(MusicLyricsColor.init(hex:)) }
        func number(_ key: String, _ fallback: Double) -> Double {
            // double(forKey:) also reads a launch argument's text, as other settings do.
            defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
        }
        return Self(font: defaults.string(forKey: fontKey) ?? "", scale: number(scaleKey, standardScale),
                    lineSpacing: number(spacingKey, 1), sungColor: color(sungColorKey), upcomingColor: color(upcomingColorKey),
                    highlightColor: color(highlightColorKey), showsNextLine: defaults.bool(forKey: nextLineKey),
                    blurStrength: number(blurKey, standardBlurStrength),
                    weight: defaults.string(forKey: weightKey) ?? "", alignment: defaults.string(forKey: alignmentKey) ?? "")
    }

    /// Writes only what differs from the default and removes the rest, so a reset leaves no keys behind.
    public func save(_ defaults: UserDefaults = .standard) {
        func put(_ key: String, _ value: Any?) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        put(Self.fontKey, font.isEmpty ? nil : font)
        put(Self.scaleKey, scale == Self.standardScale ? nil : scale)
        put(Self.spacingKey, lineSpacing == 1 ? nil : lineSpacing)
        put(Self.sungColorKey, sungColor?.hex)
        put(Self.upcomingColorKey, upcomingColor?.hex)
        put(Self.highlightColorKey, highlightColor?.hex)
        put(Self.nextLineKey, showsNextLine ? true : nil)
        put(Self.blurKey, blurStrength == Self.standardBlurStrength ? nil : blurStrength)
        put(Self.weightKey, weight.isEmpty ? nil : weight)
        put(Self.alignmentKey, alignment.isEmpty ? nil : alignment)
    }

    /// Radius for a line `distance` rows from the one being sung (the blur stops growing five rows out). At the default
    /// strength it is the original fixed blur; the current line and every line while browsing by hand are unblurred.
    public func springBlurRadius(distance: Int, size: Double, browsing: Bool = false, current: Bool = false) -> Double {
        Self.springBlurRadius(strength: blurStrength, distance: distance, size: size, browsing: browsing, current: current)
    }

    public static func springBlurRadius(strength: Double, distance: Int, size: Double, browsing: Bool = false,
                                        current: Bool = false) -> Double {
        guard !browsing, !current, strength > 0, size > 0 else { return 0 }
        return Double(min(5, max(0, distance)) + 1) * size * 0.018 * strength
    }

    private static func clamped(_ value: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

/// The lyrics window over other apps (#5169): a floating window on the Mac, Picture in Picture on iPhone and iPad.
public struct MusicFloatingLyricsSettings: Equatable, Sendable {
    public static let enabledKey = "musicFloatingLyrics"
    public static let lockedKey = "musicFloatingLyricsLocked"
    public static let twoLinesKey = "musicFloatingLyricsTwoLines"
    public var enabled: Bool
    /// Locked, the Mac window lets clicks through to what is under it and can't be dragged.
    public var locked: Bool
    /// The next line under the one being sung.
    public var twoLines: Bool

    public init(enabled: Bool = false, locked: Bool = false, twoLines: Bool = true) {
        self.enabled = enabled; self.locked = locked; self.twoLines = twoLines
    }

    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        Self(enabled: defaults.bool(forKey: enabledKey), locked: defaults.bool(forKey: lockedKey),
             twoLines: defaults.object(forKey: twoLinesKey) == nil ? true : defaults.bool(forKey: twoLinesKey))
    }

    public func save(_ defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(locked, forKey: Self.lockedKey)
        defaults.set(twoLines, forKey: Self.twoLinesKey)
    }
}

extension MusicLyrics {
    /// The line worth showing under `index` as the one coming next (#4848): the next lead line with words, skipping
    /// background voices, blank breaks and lines sung at the same time as this one. Before the first line it is the
    /// first line; lyrics without times have no next line.
    public func nextLine(after index: Int?) -> Int? {
        guard synced, !lines.isEmpty else { return nil }
        let start = index.map { $0 + 1 } ?? 0
        let after = index.flatMap { lines.indices.contains($0) ? lines[$0].time : nil }
        guard start < lines.count else { return nil }
        return (start..<lines.count).first { candidate in
            let line = lines[candidate]
            guard line.isBackground != true, !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if let after, line.time <= after { return false }
            return true
        }
    }

    /// What a one- or two-line view shows: the line being sung and, when asked for, the next one.
    public func preview(current: Int?, showsNext: Bool) -> (current: Int?, next: Int?) {
        let shown = current.flatMap { lines.indices.contains($0) && !lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty ? $0 : nil }
        return (shown, showsNext ? nextLine(after: current) : nil)
    }

    /// The lines a window of `count` lines shows around `current`, `before` of them ahead of it. With the next line on,
    /// a window of two shows the line being sung and the next instead of the one before (#4848).
    public static func window(current: Int?, count lineCount: Int, total: Int, before: Int, showsNext: Bool) -> Range<Int> {
        guard total > 0, lineCount > 0 else { return 0..<0 }
        let lead = showsNext && lineCount <= 2 ? 0 : before
        let start = min(max(0, (current ?? 0) - (current == nil ? 0 : lead)), max(0, total - lineCount))
        return start..<min(total, start + lineCount)
    }
}

extension MusicLyrics {
    /// Lyrics for a settings preview: `texts` one after another, `seconds` apart, each sung word by word (character by
    /// character for text without spaces) over the first 80% of its time.
    public static func preview(_ texts: [String], seconds: Double = 3) -> MusicLyrics {
        let lines = texts.enumerated().map { index, text -> MusicLyricLine in
            let start = Double(index) * seconds
            let parts = text.components(separatedBy: " ")
            let pieces = parts.count > 1 ? parts.enumerated().map { $0.offset < parts.count - 1 ? $0.element + " " : $0.element }
                : text.map(String.init)
            let step = seconds * 0.8 / Double(max(1, pieces.count))
            let words = pieces.enumerated().map { offset, piece in
                MusicLyricWord(time: start + Double(offset) * step, endTime: start + Double(offset + 1) * step, text: piece)
            }
            return MusicLyricLine(time: start, text: text, endTime: start + seconds, words: words)
        }
        return MusicLyrics(lines: lines, synced: true, platform: .qq)
    }
}

/// Music Settings › Auto-Hide Controls in Lyrics (`musicLyricsAutoHide`, #8165). Off until switched on.
/// Standard Now Playing already fills the screen with the lines when this is on; Turntable uses the same rule (#10019).
public enum MusicLyricsAutoHide {
    public static let key = "musicLyricsAutoHide"

    /// Whether the idle wait may fade the title, controls and deck, leaving the lyrics alone.
    public static func canHide(enabled: Bool, lyricsOpen: Bool, playing: Bool, hasLines: Bool,
                               timingShown: Bool = false, voiceOver: Bool = false) -> Bool {
        enabled && lyricsOpen && playing && hasLines && !timingShown && !voiceOver
    }
}
