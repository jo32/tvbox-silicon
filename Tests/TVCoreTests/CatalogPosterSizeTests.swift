import Testing
@testable import TVCore

struct CatalogPosterSizeTests {
    /// How many covers an adaptive grid fits across.
    private func across(_ size: CatalogPosterSize, width: Double) -> Int {
        Int((width + 10) / (size.minimumWidth(standard: 104) + 10))
    }

    @Test func mediumKeepsTheUsualWidth() {
        #expect(CatalogPosterSize.medium.minimumWidth(standard: 104) == 104)
        #expect(CatalogPosterSize.medium.minimumWidth(standard: 220) == 220)
    }

    @Test func eachSizeDiffersOnEveryPhone() {
        for width in [343.0, 361, 408] {
            #expect(across(.large, width: width) == 2)
            #expect(across(.medium, width: width) == 3)
            #expect(across(.small, width: width) == 4)
        }
    }
}
