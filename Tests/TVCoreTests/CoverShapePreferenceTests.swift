import Foundation
import Testing
@testable import TVCore

struct CoverShapePreferenceTests {
    @Test func landscapeFillUsesLandscapeRatioAndDisablesLetterboxing() {
        #expect(!CoverShapePreference.automatic.isLandscape)
        #expect(CoverShapePreference.landscape.isLandscape)
        #expect(CoverShapePreference.landscapeFill.isLandscape)

        #expect(!CoverShapePreference.automatic.fillsFrame)
        #expect(!CoverShapePreference.landscape.fillsFrame)
        #expect(CoverShapePreference.landscapeFill.fillsFrame)

        #expect(CoverShapePreference.landscapeFill.shape(nil) == CoverShapePreference.landscapeShape)
        #expect(CoverShapePreference.landscapeFill.shape(CoverShape.poster) == CoverShapePreference.landscapeShape)
        #expect(CoverShapePreference.landscapeFill.shape(4.0 / 3.0) == 4.0 / 3.0)

        #expect(CoverShapePreference.automatic.letterboxShape(for: 16.0 / 9.0) == 16.0 / 9.0)
        #expect(CoverShapePreference.landscape.letterboxShape(for: 16.0 / 9.0) == 16.0 / 9.0)
        #expect(CoverShapePreference.landscapeFill.letterboxShape(for: 16.0 / 9.0) == nil)
        #expect(CoverShapePreference.landscapeFill.letterboxShape(for: CoverShape.poster) == CoverShape.poster)
    }

    @Test func storedInitRoundTripsLandscapeFill() {
        #expect(CoverShapePreference(stored: CoverShapePreference.landscapeFill.rawValue) == .landscapeFill)
        #expect(CoverShapePreference(stored: "unknown") == .automatic)
    }
}
