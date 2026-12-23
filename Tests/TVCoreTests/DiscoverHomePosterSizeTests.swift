import Testing
@testable import TVCore

private func posterWidth(_ available: Double) -> Double {
    DiscoverHomePosterSize.width(available: available, base: 156, gutter: 17, spacing: 18)
}

@Test func discoverHomePostersKeepCompactWindowSize() {
    #expect(posterWidth(600) == 156)
    #expect(posterWidth(1060) == 156)
    #expect(posterWidth(0) == 156)
    #expect(posterWidth(.infinity) == 156)
    #expect(posterWidth(.nan) == 156)
}

@Test func discoverHomePostersGrowWithWideContentAndRemainBounded() {
    #expect(posterWidth(1324) == 200)
    #expect(posterWidth(1564) == 240)
    #expect(posterWidth(1920) == 260)
    #expect(posterWidth(3000) == 260)
    // Actual content width, not the display's width: taking room for a sidebar shrinks the cards again.
    #expect(posterWidth(1324 - 264) == 156)
}
