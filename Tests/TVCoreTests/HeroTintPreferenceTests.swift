import Foundation
import Testing
@testable import TVCore

@Test func neutralHeroArtworkFadesBeforeControls() {
    #expect(HeroTintPreference.standard)
    #expect(HeroTintPreference.fadeEnd(height: 660) == 0.56)
    #expect(HeroTintPreference.fadeEnd(height: 460) == 0.5)
    #expect(HeroTintPreference.fadeEnd(height: 280) < 0.2)
    #expect(HeroTintPreference.fadeEnd(height: 0) == 0)
    #expect(HeroTintPreference.fadeEnd(height: .infinity) == 0)
}
