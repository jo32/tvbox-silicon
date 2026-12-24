import Foundation
import Testing
@testable import TVCore

struct QuarkShareSelectorTests {
    @Test func explicitEmptyFileSelectorIsNotAnUnspecifiedFile() throws {
        // Only URL syntax is inspected: these are synthetic tokens, with no requests.
        let base = "https://pan.quark.cn/s/fixture_share"
        let unspecified = try #require(QuarkShareLink(url: URL(string: base)!))
        #expect(unspecified.file == nil)
        let chosen = try #require(QuarkShareLink(url: URL(string: base + "?fid=fixture_file")!))
        #expect(chosen.file == "fixture_file")
        let roundTrip = try #require(QuarkShareLink(url: URL(string: unspecified.address(file: "fixture_file"))!))
        #expect(roundTrip == chosen)

        for invalid in ["?fid", "?fid=", "?fid&fid=fixture_file", "?other=anything&fid"] {
            #expect(QuarkShareLink(url: URL(string: base + invalid)!) == nil)
        }
        // An unrelated unvalued query item doesn't supply a file selector.
        #expect(QuarkShareLink(url: URL(string: base + "?other")!)?.file == nil)
        #expect(QuarkShareLink(url: URL(string: base + "?other")!) != nil)
    }
}
