import Foundation
import Testing
@testable import TVCore

@Test func favoritePosterHeaderValuesCannotBeMistakenForSuffixDelimiters() throws {
    let origin = try #require(URL(string: "https://example.invalid/source.json"))
    let poster = try #require(URL(string: "https://example.invalid/example.png"))
    for delimiter in ["@Referer=", "@Cookie=", "@User-Agent=", "@Headers=", "@rEfErEr="] {
        let headers = ["X-Sample": "left" + delimiter + "right", "X-Other": "name@example.invalid"]
        let favorite = FavoriteVideo(origin: origin, sourceKey: "example", sourceName: "Example", videoID: "sample",
                                     videoName: "Sample", poster: poster, posterHeaders: headers, year: nil)
        let listing = try #require(favorite.listingVideo())
        #expect(listing.poster == poster)
        #expect(listing.posterHeaders == headers)
        #expect(listing.id == favorite.videoID)
    }
}
