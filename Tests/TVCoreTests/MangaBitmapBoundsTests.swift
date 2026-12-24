import Foundation
import Testing
@testable import TVCore

struct MangaBitmapBoundsTests {
    @Test func bitmapAllocationRejectsOverflowAndOversizedDimensions() throws {
        let bitmaps = MangaBitmaps()
        for (width, height) in [(Int.max, 2), (2, Int.max), (120_000_001, 1), (1, 120_000_001), (0, 1), (1, -1)] {
            let result = try bitmaps.handle(["function": "emptyImage", "width": width, "height": height])
            #expect(result == nil)
        }
    }

    @Test func smallBitmapKeepsItsRequestedDimensions() throws {
        let bitmaps = MangaBitmaps()
        let result = try #require(bitmaps.handle(["function": "emptyImage", "width": 3, "height": 2]))
        let key = try #require(Int(result))
        #expect(try bitmaps.handle(["function": "getWidth", "key": key]) == "3")
        #expect(try bitmaps.handle(["function": "getHeight", "key": key]) == "2")
    }
}
