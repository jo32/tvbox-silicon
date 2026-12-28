import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import TVCore

struct SubtitleStyleTests {
    private func value<T>(_ attributes: [String: Any], _ key: CFString, as: T.Type = T.self) -> T? {
        attributes[key as String] as? T
    }

    /// #547: the standard style has no box behind the letters, and a shadow keeps them readable instead.
    @Test func standardSubtitlesHaveNoBoxAndAShadow() throws {
        let style = SubtitleStyle()
        #expect(style.backdrop == .none && style.backdrop.opacity == 0 && style.edge == .shadow)
        #expect(style.x == 0.5 && style.y == SubtitleStyle.bottom && style.width == 0.9)
        let attributes = style.attributes
        #expect(value(attributes, kCMTextMarkupAttribute_ForegroundColorARGB, as: [Double].self) == [1, 1, 1, 1])
        #expect(value(attributes, kCMTextMarkupAttribute_CharacterEdgeStyle, as: String.self) == kCMTextMarkupCharacterEdgeStyle_DropShadow as String)
        #expect(value(attributes, kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight, as: Double.self) == 5)
        #expect(value(attributes, kCMTextMarkupAttribute_BoldStyle, as: Bool.self) == false)
        #expect(value(attributes, kCMTextMarkupAttribute_FontFamilyName, as: String.self) == nil)
        // AVPlayer's renderer places a cue itself (the app's overlay does the placing), so the rule says nothing about it.
        #expect(attributes[kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection as String] == nil)
        // AVFoundation takes them as one rule over every cue.
        #expect(AVTextStyleRule(textMarkupAttributes: attributes) != nil)
    }

    @Test func choicesBecomeTextMarkup() throws {
        var style = SubtitleStyle()
        style.x = 0.3; style.size = 7; style.font = "Georgia"
        style.bold = true; style.italic = true; style.color = .yellow; style.edge = .outline; style.backdrop = .translucent
        let attributes = style.attributes
        #expect(value(attributes, kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight, as: Double.self) == 7)
        #expect(value(attributes, kCMTextMarkupAttribute_FontFamilyName, as: String.self) == "Georgia")
        #expect(value(attributes, kCMTextMarkupAttribute_BoldStyle, as: Bool.self) == true)
        #expect(value(attributes, kCMTextMarkupAttribute_ItalicStyle, as: Bool.self) == true)
        #expect(value(attributes, kCMTextMarkupAttribute_ForegroundColorARGB, as: [Double].self) == [1, 1, 0.86, 0.2])
        #expect(value(attributes, kCMTextMarkupAttribute_CharacterEdgeStyle, as: String.self) == kCMTextMarkupCharacterEdgeStyle_Uniform as String)
        #expect(AVTextStyleRule(textMarkupAttributes: attributes) != nil)
        // Centred at 30% across, the box the lines wrap in is 60% wide, so it stays on the picture.
        #expect(abs(style.width - 0.6) < 1e-9)
    }

    @Test func outOfRangeValuesStayOnThePicture() {
        var style = SubtitleStyle()
        style.x = -3; style.y = .infinity; style.size = 40; style.font = "  "
        let clamped = style.clamped
        #expect(clamped.x == 0.15 && clamped.y == SubtitleStyle.bottom && clamped.size == SubtitleStyle.sizes.upperBound && clamped.font == nil)
        #expect(clamped.width > 0.29 && clamped.width < 0.31)
        style.y = -1
        #expect(style.clamped.y == 0)
    }

    @Test func savedStylesComeBackAndOddOnesFallBack() throws {
        let defaults = try #require(UserDefaults(suiteName: "SubtitleStyleTests-\(UUID().uuidString)"))
        #expect(SubtitleStyle.load(defaults) == SubtitleStyle())
        var style = SubtitleStyle()
        style.y = 0.3; style.edge = .raised; style.font = "Menlo"
        style.save(defaults)
        #expect(SubtitleStyle.load(defaults) == style)
        // A newer app's colour, or a field an older one never wrote, falls back to the standard choice.
        defaults.set(Data(#"{"color":"ultraviolet","bold":true,"size":2}"#.utf8), forKey: SubtitleStyle.key)
        let odd = SubtitleStyle.load(defaults)
        #expect(odd.color == .white && odd.bold && odd.size == SubtitleStyle.sizes.lowerBound && odd.y == SubtitleStyle.bottom)
        defaults.set(Data("not json".utf8), forKey: SubtitleStyle.key)
        #expect(SubtitleStyle.load(defaults) == SubtitleStyle())
    }

    /// #2725: the script is a new field, so a style saved before it must still read, in the script the text arrived in.
    @Test func stylesSavedBeforeTheScriptChoiceStillLoad() throws {
        let defaults = try #require(UserDefaults(suiteName: "SubtitleStyleTests-\(UUID().uuidString)"))
        // Exactly what 1.8.33 saved: no "script" key.
        let old = #"{"x":0.5,"y":0.92,"size":6,"bold":true,"italic":false,"color":"yellow","edge":"outline","backdrop":"none","positionWasChosen":false}"#
        defaults.set(Data(old.utf8), forKey: SubtitleStyle.key)
        let style = SubtitleStyle.load(defaults)
        #expect(style.script == .original)
        #expect(style.size == 6 && style.bold && style.color == .yellow && style.edge == .outline)
        // A JSON object with nothing in it at all must not throw either.
        #expect((try? JSONDecoder().decode(SubtitleStyle.self, from: Data("{}".utf8)))?.script == .original)
    }

    @Test func theScriptChoiceRoundTrips() throws {
        var style = SubtitleStyle()
        style.script = .traditional
        let data = try JSONEncoder().encode(style)
        #expect(try JSONDecoder().decode(SubtitleStyle.self, from: data).script == .traditional)
        // A choice a newer app wrote falls back to the standard one rather than failing to read the style.
        let odd = #"{"script":"bopomofo"}"#
        #expect(try JSONDecoder().decode(SubtitleStyle.self, from: Data(odd.utf8)).script == .original)
        // Equatable still tells the choices apart.
        var other = style
        other.script = .simplified
        #expect(style != other)
        #expect(SubtitleStyle().script == .original)
    }

    /// #2725: the lines are converted after `lines(_:)` has broken the cues up, in the chosen script's own phrases.
    @Test func theScriptConvertsSubtitleLines() {
        var style = SubtitleStyle()
        style.script = .traditional
        let lines = SubtitleStyle.lines(["头发很长\n后来我们干杯了"])
        #expect(style.script.convert(lines) == ["頭髮很長", "後來我們乾杯了"])
        style.script = .original
        #expect(style.script.convert(lines) == lines)
    }

    @Test func newSettingsKeepLegacyDefaultsAndRoundTrip() throws {
        let legacy = try JSONDecoder().decode(SubtitleStyle.self, from: Data(#"{"size":6,"color":"yellow","edge":"outline"}"#.utf8))
        #expect(legacy.opacity == 1 && legacy.usesCustomStyle && legacy.correctsPGSAspectRatio)
        #expect(legacy.customColor == nil && legacy.backgroundColor == nil)
        #expect(legacy.outlineColor == .black && legacy.shadowColor == .black)
        #expect(legacy.outlineWidth == 1 && legacy.shadowRadius == 1)
        #expect(!legacy.hdrEnabled && legacy.hdrBrightness == 2)
        #expect(legacy.foregroundRGBA == .init(red: 1, green: 0.86, blue: 0.2))
        var custom = legacy
        custom.opacity = 0.4; custom.usesCustomStyle = false; custom.correctsPGSAspectRatio = false
        custom.customColor = .init(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.8)
        custom.backgroundColor = .init(red: 0.9, green: 0.3, blue: 0.1, alpha: 0.2)
        custom.outlineColor = .init(red: 0.3, green: 0.5, blue: 0.7, alpha: 0.6)
        custom.shadowColor = .init(red: 0.8, green: 0.4, blue: 0.2, alpha: 0.5)
        custom.outlineWidth = 2.5; custom.shadowRadius = 3.5
        custom.hdrEnabled = true; custom.hdrBrightness = 3
        let data = try JSONEncoder().encode(custom)
        #expect(try JSONDecoder().decode(SubtitleStyle.self, from: data) == custom)
    }

    @Test func primaryAndSecondaryStylesMigrateAndRemainIndependent() throws {
        let name = "SubtitleStyleSlots-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var primary = SubtitleStyle()
        primary.size = 7; primary.color = .yellow; primary.opacity = 0.65
        primary.save(defaults)
        #expect(SubtitleStyle.Slot.primary.key == SubtitleStyle.key)
        #expect(defaults.data(forKey: SubtitleStyle.Slot.secondary.key) == nil)
        var secondary = SubtitleStyle.load(for: .secondary, defaults: defaults)
        #expect(secondary == SubtitleStyle.defaultStyle(for: .secondary, primary: primary))
        #expect(secondary.y == 0.08 && secondary.size == 7 && secondary.opacity == 0.65)
        secondary.size = 4; secondary.opacity = 0.3; secondary.hdrEnabled = true
        secondary.customColor = .init(red: 0.7, green: 0.2, blue: 0.9, alpha: 0.6)
        secondary.save(for: .secondary, defaults: defaults)
        #expect(SubtitleStyle.load(defaults) == primary)
        primary.size = 8; primary.place(at: CGPoint(x: 0.3, y: 0.1)); primary.save(defaults)
        #expect(SubtitleStyle.load(for: .primary, defaults: defaults) == primary)
        #expect(SubtitleStyle.load(for: .secondary, defaults: defaults) == secondary)
        defaults.removeObject(forKey: SubtitleStyle.Slot.secondary.key)
        #expect(SubtitleStyle.load(for: .secondary, defaults: defaults).y == SubtitleStyle.bottom)
        defaults.set(Data("not json".utf8), forKey: SubtitleStyle.Slot.secondary.key)
        #expect(SubtitleStyle.load(for: .secondary, defaults: defaults) == SubtitleStyle.defaultStyle(for: .secondary, primary: primary))
    }

    @Test func appearanceNumbersAndColoursAreClampedBeforeSaving() throws {
        let name = "SubtitleStyleClamp-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var style = SubtitleStyle()
        style.opacity = -.infinity; style.outlineWidth = .nan; style.shadowRadius = .infinity; style.hdrBrightness = .nan
        style.customColor = .init(red: -.infinity, green: 4, blue: -1, alpha: .nan)
        style.backgroundColor = .init(red: 0.2, green: 0.3, blue: 0.4, alpha: 9)
        style.outlineColor = .init(red: 0.5, green: 0.6, blue: 0.7, alpha: -3)
        #expect(style.clamped.opacity == 1 && style.clamped.outlineWidth == 1 && style.clamped.shadowRadius == 1)
        #expect(style.clamped.hdrBrightness == 2)
        #expect(style.clamped.customColor == .init(red: 0, green: 1, blue: 0))
        #expect(style.clamped.backgroundRGBA.alpha == 1 && style.clamped.outlineColor.alpha == 0)
        style.save(for: .secondary, defaults: defaults)
        #expect(SubtitleStyle.load(for: .secondary, defaults: defaults) == style.clamped)
        style.opacity = -1; style.outlineWidth = -1; style.shadowRadius = 9; style.hdrBrightness = 9
        #expect(style.clamped.opacity == 0 && style.clamped.outlineWidth == 0 && style.clamped.shadowRadius == 5)
        #expect(style.clamped.hdrBrightness == 4)
        style.opacity = 2; style.outlineWidth = 9; style.shadowRadius = -1; style.hdrBrightness = -1
        #expect(style.clamped.opacity == 1 && style.clamped.outlineWidth == 5 && style.clamped.shadowRadius == 0)
        #expect(style.clamped.hdrBrightness == 1)
        let rgba = try JSONDecoder().decode(SubtitleStyle.RGBA.self, from: Data(#"{"red":0.3,"green":0.5,"blue":0.7}"#.utf8))
        #expect(rgba.alpha == 1)
    }

    @Test func combinedOutlineAndShadowRoundTripsAndFallsBackToNativeOutline() throws {
        var style = SubtitleStyle()
        style.edge = .outlineAndShadow
        let data = try JSONEncoder().encode(style)
        #expect(try JSONDecoder().decode(SubtitleStyle.self, from: data).edge == .outlineAndShadow)
        #expect(style.edge.title == L10n.text("Outline and Shadow"))
        #expect(value(style.attributes, kCMTextMarkupAttribute_CharacterEdgeStyle, as: String.self) == kCMTextMarkupCharacterEdgeStyle_Uniform as String)
        #expect(AVTextStyleRule(textMarkupAttributes: style.attributes) != nil)
        #expect(SubtitleStyle().edge == .shadow)
    }

    @Test func freeColourAndOverlayOpacityReachNativeTextMarkup() {
        var style = SubtitleStyle()
        style.color = .yellow
        style.customColor = .init(red: 0.25, green: 0.5, blue: 0.75, alpha: 0.4)
        style.opacity = 0.5
        #expect(value(style.attributes, kCMTextMarkupAttribute_ForegroundColorARGB, as: [Double].self) == [0.2, 0.25, 0.5, 0.75])
        style.backgroundColor = .init(red: 0.8, green: 0.2, blue: 0.1, alpha: 0.6)
        #expect(style.backgroundRGBA == style.backgroundColor)
        style.backgroundColor = nil; style.backdrop = .translucent
        #expect(style.backgroundRGBA.alpha == style.backdrop.opacity)
    }

    @Test func disablingCustomTypographyPreservesPlaybackAdjustments() {
        var style = SubtitleStyle()
        style.place(at: CGPoint(x: 0.3, y: 0.2))
        style.size = 8; style.font = "Georgia"; style.bold = true; style.italic = true; style.edge = .outline
        style.customColor = .init(red: 1, green: 0, blue: 0); style.backgroundColor = .white
        style.outlineWidth = 4; style.shadowRadius = 3; style.script = .traditional; style.opacity = 0.4
        style.hdrEnabled = true; style.hdrBrightness = 3
        style.usesCustomStyle = false
        let text = style.effectiveTextStyle
        #expect(text.font == nil && !text.bold && !text.italic && text.edge == .shadow)
        #expect(text.customColor == nil && text.backgroundColor == nil && text.foregroundRGBA == .white)
        #expect(text.outlineWidth == 1 && text.shadowRadius == 1)
        #expect(text.size == 8 && text.x == style.x && text.y == style.y && !text.followsSourcePosition)
        #expect(text.opacity == 0.4 && text.script == .traditional && text.hdrEnabled && text.hdrBrightness == 3)
        #expect(value(text.attributes, kCMTextMarkupAttribute_ForegroundColorARGB, as: [Double].self) == [0.4, 1, 1, 1])
    }

    /// A legible output hands over one string for each cue on screen, each perhaps several lines.
    @Test func cuesBecomeLines() {
        #expect(SubtitleStyle.lines(["你好\n世界 ", "", "  Second\r\n\nthird"]) == ["你好", "世界", "Second", "third"])
        #expect(SubtitleStyle.lines([]).isEmpty)
    }

    /// #6691: mpv draws a file's own subtitles, so Subtitle Style reaches it as properties: the size as mpv's scaled
    /// pixels (720 to the picture's height), the place only once chosen, a box only when one is picked.
    @Test func mpvPropertiesFollowTheStyle() {
        func properties(_ style: SubtitleStyle) -> [String: String] {
            Dictionary(style.mpvProperties.map { ($0.name, $0.value) }) { first, _ in first }
        }
        let standard = properties(SubtitleStyle())
        #expect(standard["sub-font-size"] == "36.00")
        #expect(standard["sub-pos"] == "100")
        #expect(standard["sub-border-style"] == "outline-and-shadow")
        #expect(standard["sub-color"] == "1.000/1.000/1.000/1.000")
        var large = SubtitleStyle()
        large.size = 9
        large.backdrop = .solid
        large.edge = .none
        large.place(at: CGPoint(x: 0.5, y: SubtitleStyle.top))
        let chosen = properties(large)
        #expect(chosen["sub-font-size"] == "64.80")
        #expect(chosen["sub-border-style"] == "background-box")
        #expect(chosen["sub-outline-size"] == "0.00" && chosen["sub-shadow-offset"] == "0.00")
        let pos = Double(chosen["sub-pos"] ?? "") ?? -1
        #expect(pos > 5 && pos < 25)
    }
}

@Test func secondaryStyleFollowsPrimaryOnlyWhenChosen() throws {
    var style = SubtitleStyle.defaultStyle(for: .secondary)
    #expect(!style.followsPrimary)
    style.followsPrimary = true
    let saved = try JSONEncoder().encode(style)
    #expect(try JSONDecoder().decode(SubtitleStyle.self, from: saved).followsPrimary)
    // A style saved before the choice existed keeps its own band.
    var object = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
    object.removeValue(forKey: "followsPrimary")
    let older = try JSONSerialization.data(withJSONObject: object)
    #expect(!(try JSONDecoder().decode(SubtitleStyle.self, from: older).followsPrimary))
}
