import Foundation
import Testing
@testable import TVCore

/// Parse synthetic playlist text only; no segment or key is fetched.
@Suite struct DownloadTransferBoundaryTests {
    private let base = URL(string: "https://example.invalid/index.m3u8")!

    @Test func explicitByteRangesRejectOverflowAndMalformedFields() {
        for value in ["2@9223372036854775807", "1@-1", "0@0", "1@oops", "1@", "1@0@1", "@1"] {
            let segment = "#EXTM3U\n#EXTINF:1,\n#EXT-X-BYTERANGE:\(value)\na.mp4\n#EXT-X-ENDLIST\n"
            #expect(throws: TransferError.notMedia) { try HLS.localize(segment, base: base) }
            let map = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\",BYTERANGE=\"\(value)\"\n#EXTINF:1,\na.mp4\n#EXT-X-ENDLIST\n"
            #expect(throws: TransferError.notMedia) { try HLS.localize(map, base: base) }
        }
    }

    @Test func implicitByteRangeAtIntegerBoundaryDoesNotOverflow() throws {
        let prefix = "#EXTM3U\n#EXTINF:1,\n#EXT-X-BYTERANGE:2@9223372036854775805\na.mp4\n"
        let valid = try HLS.localize(prefix + "#EXT-X-ENDLIST\n", base: base)
        #expect(valid.parts.first?.range == (Int64.max - 2)...(Int64.max - 1))
        let overflow = prefix + "#EXTINF:1,\n#EXT-X-BYTERANGE:1\na.mp4\n#EXT-X-ENDLIST\n"
        #expect(throws: TransferError.notMedia) { try HLS.localize(overflow, base: base) }
    }
}
