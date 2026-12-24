import Testing
@testable import TVCore

// The loading tiles have the shape of what they stand in for: 16:9 for videos, posters for anime and films.
@Test func bilibiliCategoriesOfPosters() {
    for id in ["pgc_1", "pgc_2", "my_bangumi", "my_follow"] { #expect(BilibiliAPI.listsPosters(category: id)) }
    for id in ["", "recommend", "popular", "rank_0", "my_later", "up_123"] { #expect(!BilibiliAPI.listsPosters(category: id)) }
}
