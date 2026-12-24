#if os(tvOS) || os(macOS)
import Foundation
import Testing
@testable import TVCore

struct BilibiliCastRequestTests {
    @Test func requestBodyLengthPreservesValidAndMissingLengths() {
        #expect(BilibiliCastReceiver.requestBodyLength("GET /description.xml HTTP/1.1\r\nHost: fixture") == 0)
        #expect(BilibiliCastReceiver.requestBodyLength("POST /control HTTP/1.1\r\nContent-Length: 0") == 0)
        #expect(BilibiliCastReceiver.requestBodyLength("POST /control HTTP/1.1\r\ncOnTeNt-LeNgTh:  42 \t") == 42)
        #expect(BilibiliCastReceiver.requestBodyLength("POST /control HTTP/1.1\r\nContent-Length: \(Int.max)") == Int.max)
    }

    @Test func requestBodyLengthRejectsMalformedValuesBeforeSlicing() {
        for field in ["-1", String(Int.min), "1.5", "invalid", "", String(Int.max) + "0"] {
            #expect(BilibiliCastReceiver.requestBodyLength("POST /control HTTP/1.1\r\nContent-Length: \(field)") == nil)
        }
    }
}
#endif
