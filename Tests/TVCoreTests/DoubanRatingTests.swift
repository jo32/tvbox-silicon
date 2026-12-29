import Foundation
import Testing
@testable import TVCore

@Suite struct DoubanRatingTests {
    @Test func readsTheScoreAndCount() {
        let json = #"{"title":"x","rating":{"count":2238783,"max":10,"star_count":4.5,"value":9.4}}"#
        #expect(DoubanRating.parseScore(Data(json.utf8)) == DoubanRating.Score(value: 9.4, count: 2238783))
    }

    @Test func readsTheSubjectsCoverThreeWaysAndMissingIsSilent() {
        let large = #"{"title":"x","pic":{"large":"https://img1.doubanio.com/view/photo/l.jpg","normal":"https://img1.doubanio.com/view/photo/n.jpg"}}"#
        #expect(DoubanRating.parsePoster(Data(large.utf8)) == URL(string: "https://img1.doubanio.com/view/photo/l.jpg"))
        let normal = #"{"title":"x","pic":{"normal":"https://img1.doubanio.com/view/photo/n.jpg"}}"#
        #expect(DoubanRating.parsePoster(Data(normal.utf8)) == URL(string: "https://img1.doubanio.com/view/photo/n.jpg"))
        let cover = #"{"title":"x","cover":{"url":"https://img1.doubanio.com/view/photo/c.jpg"}}"#
        #expect(DoubanRating.parsePoster(Data(cover.utf8)) == URL(string: "https://img1.doubanio.com/view/photo/c.jpg"))
        // No picture, an empty one, one in another shape, and a plain-http address all read as none, and
        // none of them costs the score in the same answer.
        for json in [#"{"title":"x"}"#, #"{"title":"x","pic":{}}"#, #"{"title":"x","pic":"https://img1.doubanio.com/x.jpg"}"#,
                     #"{"title":"x","pic":{"large":"http://img1.doubanio.com/x.jpg"}}"#] {
            #expect(DoubanRating.parsePoster(Data(json.utf8)) == nil)
        }
        let odd = #"{"title":"x","type":"tv","pic":"odd","rating":{"value":8.1,"count":123}}"#
        #expect(DoubanRating.parseScore(Data(odd.utf8)) == DoubanRating.Score(value: 8.1, count: 123))
    }

    @Test func doubansCoverOnlyStandsInForAMissingOne() throws {
        let own = URL(string: "https://example.com/own.jpg")!
        let douban = URL(string: "https://img1.doubanio.com/view/photo/l.jpg")!
        let match = DoubanRating.Match(id: "1", title: "x", mediaType: .tv, season: nil, score: nil, poster: douban)
        #expect(DoubanRating.poster(existing: own, match: match) == own)
        #expect(DoubanRating.poster(existing: nil, match: match) == douban)
        #expect(DoubanRating.poster(existing: nil, match: nil) == nil)
        // A match cached before the cover was read still decodes, with no cover.
        let cached = #"{"id":"1","title":"x","mediaType":"tv"}"#
        let decoded = try JSONDecoder().decode(DoubanRating.Match.self, from: Data(cached.utf8))
        #expect(decoded.poster == nil && decoded.score == nil)
    }

    @Test func acceptsOnlyTheMatchingWorkOrItsFirstSeason() throws {
        let json = #"""
        {"title":"法警小队 第一季","original_title":"Marshals Season 1",
         "type":"tv","year":"2026","rating":{"value":6.4,"count":123}}
        """#
        let subject = try JSONDecoder().decode(DoubanRating.Subject.self, from: Data(json.utf8))
        #expect(subject.matches(titles: ["法警小队"], year: 2026, mediaType: .tv))
        #expect(subject.matches(titles: ["marshals"], year: 2026, mediaType: .tv))
        #expect(!subject.matches(titles: ["marshals"], year: 2025, mediaType: .tv))
        #expect(!subject.matches(titles: ["marshals"], year: 2026, mediaType: .movie))
        #expect(!subject.matches(titles: ["another title"], year: 2026, mediaType: .tv))
        #expect(subject.score == DoubanRating.Score(value: 6.4, count: 123, season: 1))

        let secondSeason = json.replacingOccurrences(of: "第一季", with: "第二季")
            .replacingOccurrences(of: "Season 1", with: "Season 2")
        let sequel = try JSONDecoder().decode(DoubanRating.Subject.self, from: Data(secondSeason.utf8))
        #expect(!sequel.matches(titles: ["marshals season 2"], year: 2026, mediaType: .tv))
    }

}
