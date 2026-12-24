import Foundation
import Testing
@testable import TVCore

@Test func legacyVideoFavoriteIdentityUsesOriginalSubscriptionAndSourceKey() throws {
    let original = URL(string: "https://example.invalid/original.json")!
    let merged = URL(string: "https://example.invalid/merged.json")!
    let site = Site(key: "movies", name: "Movies", type: 1, api: "https://example.invalid/api", raw: ["key": .string("movies")])
    let renamed = Site(key: "merged-movies", name: "Movies renamed", type: 1, api: site.api,
                       raw: site.raw, provenance: SourceProvenance(origin: original, spider: nil))
    let video = Video(id: "42", name: "Sample", poster: URL(string: "https://example.invalid/poster.jpg"),
                      posterHeaders: ["X-Test": "card"], year: "2024", remarks: "Complete")
    let saved = VideoFavorite(origin: merged, site: renamed, video: video)
    #expect(saved.origin == original && saved.sourceKey == "movies")
    #expect(saved.id == VideoFavorite.id(origin: original, site: site, video: video))
    #expect(saved.id == VideoFavorite.id(origin: merged, site: renamed, video: video))
    #expect(saved.id != VideoFavorite.id(origin: merged, site: site, video: video))
    let decoded = try JSONDecoder().decode(VideoFavorite.self, from: JSONEncoder().encode(saved))
    #expect(decoded == saved && decoded.video == video)
}

@Test func legacyVideoFavoriteWithoutOptionalMetadataReconstructsCard() throws {
    let data = Data(#"{"origin":"https://example.invalid/catalog","sourceKey":"source","sourceName":"Source","videoID":"a","name":"Sample","remarks":"Note"}"#.utf8)
    let saved = try JSONDecoder().decode(VideoFavorite.self, from: data)
    #expect(saved.poster == nil && saved.posterHeaders == nil && saved.year == nil)
    let video = saved.video
    #expect(video.id == "a" && video.name == "Sample" && video.remarks == "Note")
    #expect(video.posterHeaders.isEmpty && video.episodes.isEmpty && video.synopsis.isEmpty)
    #expect(try JSONDecoder().decode(VideoFavorite.self, from: JSONEncoder().encode(saved)) == saved)
}
