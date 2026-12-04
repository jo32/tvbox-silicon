import Foundation
import ImageIO
import Testing
@testable import TVCore

/// A 1×1 PNG, as a script that decrypted a site's cover returns it in `vod_pic` (#4449).
private let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

@Test func dataImageCoversAreShownWithoutAskingTheNetwork() async throws {
    let origin = URL(string: "https://example.com/config.json")!
    let poster = try #require(PosterResource(address: "data:image/png;base64," + pixel, origin: origin))
    #expect(PosterResource.isInline(poster.url))
    #expect(poster.headers.isEmpty)
    // Named by a digest in the image cache, not by hundreds of KB of address.
    #expect(poster.cacheKey.hasPrefix("data:sha256:") && poster.cacheKey.count == 76)
    #expect(PosterResource(address: "data:image/png;base64," + pixel, origin: origin)?.cacheKey == poster.cacheKey)
    #expect(PosterResource.withoutWhitespace("ab c\r\nd\te") == "abcde" && PosterResource.withoutWhitespace(pixel) == pixel)
    // Base64 wrapped over lines, and space around the address, are read too.
    let wrapped = "  data:image/png;base64," + pixel.prefix(40) + "\n" + pixel.dropFirst(40) + "\n"
    #expect(PosterResource(address: wrapped, origin: origin)?.url == poster.url)
    let (data, _) = try await HTTPClient().get(poster.url)
    #expect(data == Data(base64Encoded: pixel))
    let image = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    #expect(image.width == 1 && image.height == 1)
    // Percent-encoded bytes, which need not be UTF-8.
    let raw = try #require(URL(string: "data:image/x-test,%89PNG%0d%0a"))
    #expect(try await HTTPClient().get(raw).0 == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]))
    // Only images are covers.
    #expect(PosterResource(address: "data:text/html,<b>hi</b>", origin: origin) == nil)
    await #expect(throws: TVError.self) { try await HTTPClient().get(URL(string: "data:image/png;base64")!) }
}

@Test func dataImageCoversStayOutOfSavedLists() throws {
    let origin = URL(string: "https://example.com/config.json")!
    let site = Site(key: "shorts", name: "Shorts", type: 3, api: "https://api.example/shorts.js", raw: ["key": .string("shorts")])
    let video = try #require(Video(json: ["vod_id": .string("1"), "vod_name": .string("Short"),
                                          "vod_pic": .string("data:image/png;base64," + pixel)], origin: origin))
    #expect(video.poster.map(PosterResource.isInline) == true)
    let episode = Episode(id: "1-1", name: "Episode 1", address: "https://media.example/1.m3u8", flag: "line", videoID: "1")
    #expect(PlaybackHistoryContext(origin: origin, site: site, video: video, episode: episode).poster == nil)
    #expect(VideoFavorite(origin: origin, site: site, video: video).poster == nil)
    #expect(FavoriteVideo(origin: origin, site: site, video: video).poster == nil)
    // An ordinary cover is still kept.
    let plain = try #require(Video(json: ["vod_id": .string("2"), "vod_name": .string("Film"), "vod_pic": .string("https://img.example/2.jpg")], origin: origin))
    #expect(VideoFavorite(origin: origin, site: site, video: plain).poster?.absoluteString == "https://img.example/2.jpg")
}
