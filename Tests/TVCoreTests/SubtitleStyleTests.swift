import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import TVCore

struct SubtitleStyleTests {
    private func value<T>(_ attributes: [String: Any], _ key: CFString, as: T.Type = T.self) -> T? {
        attributes[key as String] as? T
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

    @Test func assOverrideAndDimPresets() {
        var style = SubtitleStyle()
        #expect(style.mpvProperties.first { $0.name == "sub-ass-override" }?.value == "scale")
        style.overridesASS = true
        style.color = .softWhite
        #expect(style.mpvProperties.first { $0.name == "sub-ass-override" }?.value == "force")
        #expect(style.foregroundRGBA == SubtitleStyle.RGBA(red: 0.8, green: 0.8, blue: 0.8))
        style.color = .lightGray
        #expect(style.foregroundRGBA == SubtitleStyle.RGBA(red: 0.62, green: 0.62, blue: 0.62))
    }

    @Test func screenMarginsRoundTripAndMpvProperties() throws {
        var style = SubtitleStyle()
        #expect(!style.usesScreenMargins)
        #expect(style.mpvProperties.first { $0.name == "sub-ass-force-margins" }?.value == "no")
        style.usesScreenMargins = true
        let data = try JSONEncoder().encode(style)
        let decoded = try JSONDecoder().decode(SubtitleStyle.self, from: data)
        #expect(decoded.usesScreenMargins)
        #expect(decoded.mpvProperties.first { $0.name == "sub-ass-force-margins" }?.value == "yes")
    }

    @Test func blackBarsWidenOnlyThePlaceAndStayByThePicture() {
        var style = SubtitleStyle()
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080), film = CGRect(x: 0, y: 140, width: 1920, height: 800)
        #expect(style.area(around: film, in: screen) == film)
        style.usesScreenMargins = true
        #expect(style.area(around: film, in: screen) == screen)
        // A phone held upright: by the picture, not at the foot of the screen.
        let upright = CGRect(x: 0, y: 0, width: 400, height: 860), small = CGRect(x: 0, y: 330, width: 400, height: 200)
        #expect(style.area(around: small, in: upright) == CGRect(x: 0, y: 250, width: 400, height: 360))
        // Filled past the screen: no bars, nothing moves.
        let filled = CGRect(x: -200, y: -50, width: 2320, height: 1180)
        #expect(style.area(around: filled, in: screen) == filled)
    }

}
