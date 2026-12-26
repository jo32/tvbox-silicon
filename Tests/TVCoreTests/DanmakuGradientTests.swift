import Foundation
import Testing
@testable import TVCore

@Test func gradientGivesEveryCharacterAColour() {
    let white = DanmakuGradient.colors(for: "开头那么精彩🔥494", color: 0xFFFFFF)
    #expect(white.count == "开头那么精彩🔥494".count)
    #expect(Set(white).count > 3)
    #expect(DanmakuGradient.tones.contains(white[0]))
    // The same comment looks the same each time.
    #expect(white == DanmakuGradient.colors(for: "开头那么精彩🔥494", color: 0xFFFFFF))
    // A coloured comment starts in its own colour and ends lighter.
    let red = DanmakuGradient.colors(for: "精彩", color: 0xFE0302)
    #expect(red == [0xFE0302, 0xFF8181])
    #expect(DanmakuGradient.colors(for: "", color: 0xFFFFFF).isEmpty)
    #expect(DanmakuGradient.colors(for: "a", color: 0x00CD00) == [0x00CD00])
}

@Test func gradientIsOffUnlessChosenAndFollowsColoredComments() throws {
    let name = "DanmakuGradientTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(!DanmakuGradient.enabled(defaults))
    defaults.set(true, forKey: DanmakuGradient.key)
    #expect(DanmakuGradient.enabled(defaults))
    defaults.set(false, forKey: DanmakuFilter.colorsKey)
    #expect(!DanmakuGradient.enabled(defaults))
}
