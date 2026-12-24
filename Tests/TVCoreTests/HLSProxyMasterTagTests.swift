import Foundation
import Testing
@testable import TVCore

@Test func hlsProxyRecognizesVariantDeclarationsRatherThanWordsInMediaTitles() throws {
    let origin = try #require(URL(string: "https://example.invalid/live/index.m3u8"))
    let media = """
    #EXTM3U
    # This comment mentions #EXT-X-STREAM-INF
    #EXT-X-TARGETDURATION:4
    #EXTINF:4,Example #EXT-X-STREAM-INF:BANDWIDTH=1
    part0.ts
    #EXTINF:4,
    part1.ts
    """
    let addresses = HLSProxy.addresses(in: media, origin: origin)
    #expect(addresses.map(\.url.lastPathComponent) == ["part0.ts", "part1.ts"])
    #expect(addresses.map(\.playlist) == [false, false])

    let master = "#EXTM3U\r\n #EXT-X-STREAM-INF:BANDWIDTH=1\r\nvariant.m3u8\r\n"
    let variants = HLSProxy.addresses(in: master, origin: origin)
    #expect(variants.map(\.url.lastPathComponent) == ["variant.m3u8"])
    #expect(variants.map(\.playlist) == [true])
}
