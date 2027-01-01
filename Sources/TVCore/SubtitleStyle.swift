import CoreMedia
import Foundation

/// How subtitles look in the player (#547): where they sit on the picture, their size, font, weight, colour, edge
/// and backdrop. The app draws the subtitle lines itself in this style (AVPlayer's own renderer keeps the system's
/// box behind them whatever the item's text style rules say). Where only AVPlayer can draw them, in Picture in
/// Picture, `attributes` carries what its renderer does follow. Saved under `key` as JSON.
public struct SubtitleStyle: Codable, Equatable, Sendable {
    public static let key = "subtitleStyle"
    /// Posted on the main thread when `save()` stores a new style, so a playing video takes it at once.
    public static let changed = Notification.Name("SubtitleStyleChanged")

    /// Each reading band keeps its own appearance; the primary retains the original persistence key.
    public enum Slot: String, Codable, CaseIterable, Sendable {
        case primary, secondary

        public var key: String { self == .primary ? SubtitleStyle.key : SubtitleStyle.key + ".secondary" }
    }

    /// An sRGB colour with independent opacity. Components are kept in 0...1 at the rendering/storage boundary.
    public struct RGBA: Codable, Equatable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double
        public var alpha: Double

        public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
            self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
        }

        public static let black = RGBA(red: 0, green: 0, blue: 0)
        public static let white = RGBA(red: 1, green: 1, blue: 1)

        public var clamped: RGBA {
            func channel(_ value: Double, fallback: Double = 0) -> Double {
                min(max(value.isFinite ? value : fallback, 0), 1)
            }
            return RGBA(red: channel(red), green: channel(green), blue: channel(blue), alpha: channel(alpha, fallback: 1))
        }

        private enum CodingKeys: String, CodingKey { case red, green, blue, alpha }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            red = (try? container.decode(Double.self, forKey: .red)) ?? 0
            green = (try? container.decode(Double.self, forKey: .green)) ?? 0
            blue = (try? container.decode(Double.self, forKey: .blue)) ?? 0
            alpha = (try? container.decode(Double.self, forKey: .alpha)) ?? 1
        }
    }

    public enum TextColor: String, Codable, CaseIterable, Sendable {
        case white, softWhite, lightGray, yellow, cyan, green, pink, darkGray
        /// Red, green and blue from 0 to 1.
        public var rgb: (red: Double, green: Double, blue: Double) {
            switch self {
            case .white: (1, 1, 1)
            case .softWhite: (0.8, 0.8, 0.8)
            case .lightGray: (0.62, 0.62, 0.62)
            case .yellow: (1, 0.86, 0.2)
            case .cyan: (0.45, 0.88, 1)
            case .green: (0.55, 0.95, 0.55)
            case .pink: (1, 0.62, 0.8)
            case .darkGray: (0.3, 0.3, 0.3)
            }
        }
        public var title: String {
            switch self {
            case .white: L10n.text("White")
            case .softWhite: L10n.text("Soft White")
            case .lightGray: L10n.text("Light Gray")
            case .yellow: L10n.text("Yellow")
            case .cyan: L10n.text("Cyan")
            case .green: L10n.text("Green")
            case .pink: L10n.text("Pink")
            case .darkGray: L10n.text("Dark Gray")
            }
        }
    }

    /// What sets the letters off from the picture.
    public enum Edge: String, Codable, CaseIterable, Sendable {
        case none, shadow, outline, outlineAndShadow, raised, depressed
        public var title: String {
            switch self {
            case .none: L10n.text("None")
            case .shadow: L10n.text("Drop Shadow")
            case .outline: L10n.text("Outline")
            case .outlineAndShadow: L10n.text("Outline and Shadow")
            case .raised: L10n.text("Raised")
            case .depressed: L10n.text("Depressed")
            }
        }
        var markup: CFString {
            switch self {
            case .none: kCMTextMarkupCharacterEdgeStyle_None
            case .shadow: kCMTextMarkupCharacterEdgeStyle_DropShadow
            case .outline, .outlineAndShadow: kCMTextMarkupCharacterEdgeStyle_Uniform
            case .raised: kCMTextMarkupCharacterEdgeStyle_Raised
            case .depressed: kCMTextMarkupCharacterEdgeStyle_Depressed
            }
        }
    }

    /// The box behind each line: none (#547 asked to lose the black one), see-through, or solid black.
    public enum Backdrop: String, Codable, CaseIterable, Sendable {
        case none, translucent, solid
        public var title: String {
            switch self {
            case .none: L10n.text("None")
            case .translucent: L10n.text("Translucent")
            case .solid: L10n.text("Solid")
            }
        }
        /// The black box's opacity.
        public var opacity: Double {
            switch self {
            case .none: 0
            case .translucent: 0.55
            case .solid: 1
            }
        }
    }

    /// Where the subtitle sits, as fractions of the picture. `x` is the centre of its lines across. Down, the point
    /// `y` of the way through the subtitle's own height sits `y` of the way down the picture: at 0 its top touches
    /// the picture's top, at 1 its bottom touches the bottom, and near the bottom a second line grows upwards.
    public var x = 0.5
    public var y = SubtitleStyle.bottom
    // Distinguish deliberately choosing Bottom from the identical coordinates of the default text position.
    private var positionWasChosen = false
    public var followsSourcePosition: Bool { !positionWasChosen && x == 0.5 && y == Self.bottom }

    public mutating func place(at point: CGPoint?) {
        let position = point ?? CGPoint(x: 0.5, y: Self.bottom)
        x = position.x
        y = position.y
        positionWasChosen = point != nil
    }

    /// The letters' height as a percentage of the picture's.
    public var size = 5.0
    public var relativeSize: Double { size / Self().size }
    /// A font family installed on the device; nil is the system's.
    public var font: String?
    public var bold = false
    public var italic = false
    public var color = TextColor.white
    public var edge = Edge.shadow
    public var backdrop = Backdrop.none
    /// Applies to the final overlay, including ASS and bitmap subtitles.
    public var opacity = 1.0
    /// Custom typography applies to plain text; ASS and bitmap subtitles retain their authored appearance.
    public var usesCustomStyle = true
    /// Nil preserves the legacy preset until a free colour is chosen.
    public var customColor: RGBA?
    public var backgroundColor: RGBA?
    public var outlineColor = RGBA.black
    public var shadowColor = RGBA.black
    /// Multipliers of the existing edge step, so 1 keeps the original outline/shadow appearance.
    public var outlineWidth = 1.0
    public var shadowRadius = 1.0
    /// Keep square PGS pixels when the video and subtitle canvas have different aspect ratios.
    public var correctsPGSAspectRatio = true
    /// Outputs extended linear RGB values; a compatible HDR display is required to show values above SDR white.
    public var hdrEnabled = false
    /// Luminance relative to SDR white, applied to text and decoded subtitle pictures alike.
    public var hdrBrightness = 2.0
    /// Apply custom subtitle color, font, and size over authored ASS/SSA styles (#10649, #11008).
    public var overridesASS = false
    /// The subtitle's place counts from the edges of the black bars above and below the picture, not the picture's (#11460).
    public var usesScreenMargins = false
    /// The script the lines are shown in (#2725): a Simplified Chinese subtitle can be read in Traditional characters,
    /// and the other way round. Converted after `lines(_:)` has broken the cues up, by `NovelScript`'s own transform.
    public var script = NovelScript.original
    /// Secondary only (#10246): sit right beside the primary lines instead of in its own band, so a
    /// two-line primary and a two-line secondary read as one block with no gap to cross. Off keeps the
    /// place chosen for it. Plain lines only: ASS keeps its authored place.
    public var followsPrimary = false

    public init() {}

    public static let sizes: ClosedRange<Double> = 3...9
    public static let opacities: ClosedRange<Double> = 0...1
    public static let outlineWidths: ClosedRange<Double> = 0...5
    public static let shadowRadii: ClosedRange<Double> = 0...5
    public static let hdrBrightnesses: ClosedRange<Double> = 1...4

    public var foregroundRGBA: RGBA {
        get {
            let (red, green, blue) = color.rgb
            return customColor?.clamped ?? RGBA(red: red, green: green, blue: blue)
        }
        set { customColor = newValue }
    }

    public var backgroundRGBA: RGBA {
        get { backgroundColor?.clamped ?? RGBA(red: 0, green: 0, blue: 0, alpha: backdrop.opacity) }
        set { backgroundColor = newValue }
    }

    /// Plain text has no retained source typography; switching custom styling off restores its standard appearance.
    /// Size, placement, script conversion, HDR and final opacity remain independent of the typography switch.
    public var effectiveTextStyle: SubtitleStyle {
        var style = clamped
        guard !usesCustomStyle else { return style }
        let standard = Self()
        style.font = standard.font
        style.bold = standard.bold; style.italic = standard.italic; style.color = standard.color
        style.edge = standard.edge; style.backdrop = standard.backdrop
        style.customColor = nil; style.backgroundColor = nil
        style.outlineColor = standard.outlineColor; style.shadowColor = standard.shadowColor
        style.outlineWidth = standard.outlineWidth; style.shadowRadius = standard.shadowRadius
        return style
    }

    /// Until a secondary style is saved, retain the legacy opposite reading band and inherit the main appearance.
    public static func defaultStyle(for slot: Slot, primary: SubtitleStyle = SubtitleStyle()) -> SubtitleStyle {
        var style = primary.clamped
        if slot == .secondary { style.place(at: CGPoint(x: style.x, y: style.y >= 0.5 ? 0.08 : bottom)) }
        return style
    }
    /// Positions a subtitle can be put back to with one choice: the bottom and top inside the title-safe area.
    public static let top = 0.06, middle = 0.5, bottom = 0.92

    /// The width of the box the lines wrap in, centred on `x` and kept inside the picture, as a fraction of its width.
    public var width: Double { min(0.9, 2 * min(x, 1 - x)) }

    /// Where the subtitle is placed: on `picture`, or on it with the black bars above and below it inside `bounds`. A bar counts
    /// for at most 40% of the picture's height: on a phone held upright the lines stay by the picture, not at the screen's foot.
    public func area(around picture: CGRect, in bounds: CGRect) -> CGRect {
        guard usesScreenMargins, picture.height > 0 else { return picture }
        let most = picture.height * 0.4
        let top = max(min(bounds.minY, picture.minY), picture.minY - most), foot = min(max(bounds.maxY, picture.maxY), picture.maxY + most)
        return CGRect(x: picture.minX, y: top, width: picture.width, height: foot - top)
    }

    /// The same style with its numbers kept in range: a hand-edited or older value can't push a subtitle off the picture.
    public var clamped: SubtitleStyle {
        var style = self
        style.x = min(max(x.isFinite ? x : 0.5, 0.15), 0.85)
        style.y = min(max(y.isFinite ? y : Self.bottom, 0), 1)
        style.size = min(max(size.isFinite ? size : 5, Self.sizes.lowerBound), Self.sizes.upperBound)
        style.opacity = min(max(opacity.isFinite ? opacity : 1, Self.opacities.lowerBound), Self.opacities.upperBound)
        style.outlineWidth = min(max(outlineWidth.isFinite ? outlineWidth : 1, Self.outlineWidths.lowerBound), Self.outlineWidths.upperBound)
        style.shadowRadius = min(max(shadowRadius.isFinite ? shadowRadius : 1, Self.shadowRadii.lowerBound), Self.shadowRadii.upperBound)
        style.hdrBrightness = min(max(hdrBrightness.isFinite ? hdrBrightness : 2, Self.hdrBrightnesses.lowerBound), Self.hdrBrightnesses.upperBound)
        style.customColor = customColor?.clamped; style.backgroundColor = backgroundColor?.clamped
        style.outlineColor = outlineColor.clamped; style.shadowColor = shadowColor.clamped
        if let font, font.trimmingCharacters(in: .whitespaces).isEmpty { style.font = nil }
        return style
    }

    /// The text-markup attributes for AVPlayer's own renderer (`AVTextStyleRule`), for when it draws the subtitles:
    /// the letters' size, font, weight, colour and edge. It leaves the place to the cue and draws the system's
    /// box whatever a rule says, so neither is set.
    public var attributes: [String: Any] {
        let style = effectiveTextStyle
        let foreground = style.foregroundRGBA
        var attributes: [String: Any] = [
            kCMTextMarkupAttribute_ForegroundColorARGB as String: [foreground.alpha * style.opacity, foreground.red, foreground.green, foreground.blue],
            kCMTextMarkupAttribute_CharacterEdgeStyle as String: style.edge.markup as String,
            kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight as String: style.size,
            kCMTextMarkupAttribute_BoldStyle as String: style.bold,
            kCMTextMarkupAttribute_ItalicStyle as String: style.italic,
        ]
        if let font = style.font { attributes[kCMTextMarkupAttribute_FontFamilyName as String] = font }
        return attributes
    }

    /// The saved style, or the standard one.
    public static func load(_ defaults: UserDefaults = .standard) -> SubtitleStyle {
        load(for: .primary, defaults: defaults)
    }

    public static func load(for slot: Slot, defaults: UserDefaults = .standard) -> SubtitleStyle {
        if let data = defaults.data(forKey: slot.key), let style = try? JSONDecoder().decode(SubtitleStyle.self, from: data) { return style.clamped }
        return defaultStyle(for: slot, primary: slot == .primary ? SubtitleStyle() : load(defaults))
    }

    public func save(_ defaults: UserDefaults = .standard) {
        save(for: .primary, defaults: defaults)
    }

    public func save(for slot: Slot, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(clamped) else { return }
        defaults.set(data, forKey: slot.key)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// The subtitle lines in `strings`, as a legible output hands them over: one string for each cue on screen,
    /// each perhaps several lines. Blank lines and the spaces around lines go.
    public static func lines(_ strings: [String]) -> [String] {
        strings.flatMap { $0.components(separatedBy: .newlines) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private enum CodingKeys: String, CodingKey {
        case x, y, size, font, bold, italic, color, edge, backdrop, script, positionWasChosen
        case opacity, usesCustomStyle, customColor, backgroundColor, outlineColor, shadowColor, outlineWidth, shadowRadius, correctsPGSAspectRatio
        case hdrEnabled, hdrBrightness, overridesASS, usesScreenMargins, followsPrimary
    }

    /// Fields a newer or older app didn't save keep their standard values, and unknown choices fall back to them.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = SubtitleStyle()
        x = (try? container.decodeIfPresent(Double.self, forKey: .x)) ?? standard.x
        y = (try? container.decodeIfPresent(Double.self, forKey: .y)) ?? standard.y
        positionWasChosen = (try? container.decode(Bool.self, forKey: .positionWasChosen)) ?? false
        size = (try? container.decodeIfPresent(Double.self, forKey: .size)) ?? standard.size
        font = try? container.decodeIfPresent(String.self, forKey: .font)
        bold = (try? container.decodeIfPresent(Bool.self, forKey: .bold)) ?? standard.bold
        italic = (try? container.decodeIfPresent(Bool.self, forKey: .italic)) ?? standard.italic
        color = (try? container.decodeIfPresent(TextColor.self, forKey: .color)) ?? standard.color
        edge = (try? container.decodeIfPresent(Edge.self, forKey: .edge)) ?? standard.edge
        backdrop = (try? container.decodeIfPresent(Backdrop.self, forKey: .backdrop)) ?? standard.backdrop
        opacity = (try? container.decodeIfPresent(Double.self, forKey: .opacity)) ?? standard.opacity
        usesCustomStyle = (try? container.decodeIfPresent(Bool.self, forKey: .usesCustomStyle)) ?? standard.usesCustomStyle
        customColor = try? container.decodeIfPresent(RGBA.self, forKey: .customColor)
        backgroundColor = try? container.decodeIfPresent(RGBA.self, forKey: .backgroundColor)
        outlineColor = (try? container.decodeIfPresent(RGBA.self, forKey: .outlineColor)) ?? standard.outlineColor
        shadowColor = (try? container.decodeIfPresent(RGBA.self, forKey: .shadowColor)) ?? standard.shadowColor
        outlineWidth = (try? container.decodeIfPresent(Double.self, forKey: .outlineWidth)) ?? standard.outlineWidth
        shadowRadius = (try? container.decodeIfPresent(Double.self, forKey: .shadowRadius)) ?? standard.shadowRadius
        correctsPGSAspectRatio = (try? container.decodeIfPresent(Bool.self, forKey: .correctsPGSAspectRatio)) ?? standard.correctsPGSAspectRatio
        hdrEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .hdrEnabled)) ?? standard.hdrEnabled
        hdrBrightness = (try? container.decodeIfPresent(Double.self, forKey: .hdrBrightness)) ?? standard.hdrBrightness
        overridesASS = (try? container.decodeIfPresent(Bool.self, forKey: .overridesASS)) ?? standard.overridesASS
        usesScreenMargins = (try? container.decodeIfPresent(Bool.self, forKey: .usesScreenMargins)) ?? standard.usesScreenMargins
        // Saved before #2725, so the key is missing: the subtitle keeps the script it arrived in.
        script = (try? container.decodeIfPresent(NovelScript.self, forKey: .script)) ?? standard.script
        followsPrimary = (try? container.decodeIfPresent(Bool.self, forKey: .followsPrimary)) ?? false
    }
}

extension SubtitleStyle {
    /// The style as mpv properties, for a file the mpv engine plays (#6691). mpv draws the file's own subtitles
    /// itself, and without these it kept its own size, colour and place whatever Subtitle Style said. As with the
    /// app's own drawing, they shape plain-text subtitles; ASS and picture subtitles keep their authored look.
    ///
    /// mpv measures in scaled pixels, 720 to the height it draws on: the picture's, as `size` is a share of it. The
    /// edge steps follow `subtitleEdge`'s (4% of the letters' height). A position the viewer chose moves the lines'
    /// foot to where `subtitlePlacement` puts it for one line; left alone, mpv keeps the file's own place.
    public var mpvProperties: [(name: String, value: String)] {
        let style = effectiveTextStyle
        func number(_ value: Double) -> String { String(format: "%.2f", value) }
        func color(_ rgba: RGBA, alpha: Double) -> String {
            let rgba = rgba.clamped
            return [rgba.red, rgba.green, rgba.blue, min(max(alpha, 0), 1)].map { String(format: "%.3f", $0) }.joined(separator: "/")
        }
        let letters = style.size / 100 * 720
        let step = max(1, letters * 0.04)
        let text = style.foregroundRGBA
        // mpv's shadow is a hard copy of the letters, not a blur: the app's soft shadow becomes a thin dark rim in the
        // shadow's colour, as wide as its blur, under the same offset, so the letters stand off the picture as much.
        let outline: Double, shadow: Double, rim: RGBA
        switch style.edge {
        case .none: (outline, shadow, rim) = (0, 0, style.outlineColor)
        case .shadow:
            let soft = style.shadowRadius > 0
            (outline, shadow, rim) = (soft ? step * 0.5 * style.shadowRadius : 0, soft ? step * 0.6 : 0, style.shadowColor)
        case .outline: (outline, shadow, rim) = (step * style.outlineWidth, 0, style.outlineColor)
        case .outlineAndShadow:
            (outline, shadow, rim) = (step * style.outlineWidth, style.shadowRadius > 0 ? step * 0.6 : 0, style.outlineColor)
        case .raised, .depressed: (outline, shadow, rim) = (0, step, style.outlineColor)
        }
        let box = style.backgroundRGBA
        var properties: [(name: String, value: String)] = [
            ("sub-font-size", number(letters)),
            ("sub-font", style.font ?? "sans-serif"),
            ("sub-bold", style.bold ? "yes" : "no"),
            ("sub-italic", style.italic ? "yes" : "no"),
            ("sub-color", color(text, alpha: text.alpha * style.opacity)),
            ("sub-outline-size", number(outline)),
            ("sub-outline-color", color(rim, alpha: (style.edge == .shadow ? 0.85 : 1) * rim.alpha * style.opacity)),
            ("sub-shadow-offset", number(shadow)),
            ("sub-shadow-color", color(style.shadowColor, alpha: 0.85 * style.shadowColor.alpha * style.opacity)),
            ("sub-border-style", box.alpha > 0 ? "background-box" : "outline-and-shadow"),
            ("sub-back-color", color(box, alpha: box.alpha * style.opacity)),
        ]
        // mpv's 100 is its own place, a margin above the foot; below that, the foot of the lines.
        let foot = style.y + (1 - style.y) * style.size / 100 * 1.25
        properties.append(("sub-pos", followsSourcePosition ? "100" : number(min(max(foot * 100, 0), 100))))
        properties.append(("sub-ass-override", overridesASS ? "force" : "scale"))
        // `sub-use-margins`, for plain text, is mpv's own standard; only ASS has to be told.
        properties.append(("sub-ass-force-margins", usesScreenMargins ? "yes" : "no"))
        return properties
    }
}
