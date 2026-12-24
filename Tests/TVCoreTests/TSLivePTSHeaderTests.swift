import Foundation
import Testing
@testable import TVCore

@Test func tsLivePTSRequiresFiveBytesInTheOptionalPESHeader() {
    // A synthetic PTS of 90,000 ticks; only the optional-header-length byte varies.
    let prefix: [UInt8] = [0, 0, 1, 0xe0, 0, 0, 0x80, 0x80]
    let pts: [UInt8] = [0x21, 0x00, 0x05, 0xbf, 0x21]
    let malformedLengths: [UInt8] = [0, 1, 4]
    for headerLength in malformedLengths {
        let malformed = Data(prefix + [headerLength] + pts)
        // Bytes past the declared optional header are elementary data, even if PTS-like.
        #expect(TSCutter.pts(malformed) == nil)
    }

    let valid = Data(prefix + [5] + pts)
    #expect(TSCutter.pts(valid) == 90_000)
    #expect(TSCutter.pts(Data(valid.dropLast())) == nil)
    let offset = (Data([0xff]) + valid).dropFirst()
    #expect(TSCutter.pts(offset) == 90_000)
}
