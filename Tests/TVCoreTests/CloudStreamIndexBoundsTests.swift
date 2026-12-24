import Foundation
import Testing
@testable import TVCore

struct CloudStreamIndexBoundsTests {
    @Test func extendedBoxSizesCannotOverflowOrCreateReversedRanges() {
        let prefix = box("free", size: 8)
        // The high bit of a UInt64 box length is not a valid negative Int size.
        for size in [UInt64(Int.max) + 1, UInt64.max, 0, 8] {
            #expect(CloudStreams.indexRange(prefix + extended("moov", size: size), length: 1024) == nil)
            #expect(CloudStreams.indexRange(prefix + extended("mdat", size: size), length: 1024) == nil)
        }
        // A representable length can still overflow when added to a nonzero offset.
        // Keep the existing moov clamping semantics; an mdat beyond EOF has no index to seek.
        #expect(CloudStreams.indexRange(prefix + extended("moov", size: UInt64(Int.max)), length: 1024) == 8..<1024)
        #expect(CloudStreams.indexRange(prefix + extended("mdat", size: UInt64(Int.max)), length: 1024) == nil)
        #expect(CloudStreams.indexRange(prefix + extended("free", size: UInt64(Int.max)), length: 1024) == nil)
        // Skipping a representable box past the prefix must not overflow the next loop check.
        #expect(CloudStreams.indexRange(extended("free", size: UInt64(Int.max) - 1), length: Int.max) == nil)
        #expect(CloudStreams.indexRange(prefix + box("moov", size: 8), length: 4) == nil)
        #expect(CloudStreams.indexRange(prefix + box("moov", size: 7), length: 1024) == nil)
        #expect(CloudStreams.indexRange(prefix + box("moov", size: 0), length: 8) == nil)
    }

    @Test func normalExtendedAndToEndIndexRangesStayUnchanged() {
        let prefix = box("free", size: 8)
        #expect(CloudStreams.indexRange(prefix + box("moov", size: 40), length: 1024) == 8..<48)
        #expect(CloudStreams.indexRange(prefix + box("moov", size: 0), length: 1024) == 8..<1024)
        #expect(CloudStreams.indexRange(prefix + extended("moov", size: 64), length: 1024) == 8..<72)
        #expect(CloudStreams.indexRange(prefix + extended("mdat", size: 3_000_000_000), length: 3_000_100_000)
                == 3_000_000_008..<3_000_100_000)
        #expect(CloudStreams.indexRange(prefix + extended("mdat", size: 3_000_000_000), length: 1024) == nil)
    }

    private func box(_ type: String, size: UInt32) -> Data {
        Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: size >> $0) }) + Data(type.utf8)
    }

    private func extended(_ type: String, size: UInt64) -> Data {
        box(type, size: 1) + Data([56, 48, 40, 32, 24, 16, 8, 0].map { UInt8(truncatingIfNeeded: size >> $0) })
    }
}
