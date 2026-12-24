#if os(iOS) || os(tvOS) || os(macOS)
import Foundation
import Testing
@testable import TVCore

@Test func embeddedJarReplyLengthMustBeRepresentable() {
    #expect(EmbeddedJarHost.mediaLength(.number(1)) == 1)
    #expect(EmbeddedJarHost.mediaLength(.number(4_000_000_000)) == 4_000_000_000)
    // Keep the former truncation for positive in-range numeric metadata.
    #expect(EmbeddedJarHost.mediaLength(.number(42.9)) == 42)
    let maximum = Double(Int.max).nextDown
    #expect(EmbeddedJarHost.mediaLength(.number(maximum)) == Int(exactly: maximum))
    for invalid in [Double(Int.max), .greatestFiniteMagnitude, .infinity, -.infinity, .nan, 0, -1] {
        #expect(EmbeddedJarHost.mediaLength(.number(invalid)) == nil)
    }
    #expect(EmbeddedJarHost.mediaLength(.string("42")) == nil)
    #expect(EmbeddedJarHost.mediaLength(.null) == nil)
    #expect(EmbeddedJarHost.mediaLength(nil) == nil)
}
#endif
