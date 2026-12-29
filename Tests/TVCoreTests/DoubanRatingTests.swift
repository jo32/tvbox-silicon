import Foundation
import Testing
@testable import TVCore

@Suite struct DoubanRatingTests {
    @Test func readsTheScoreAndCount() {
        let json = #"{"title":"x","rating":{"count":2238783,"max":10,"star_count":4.5,"value":9.4}}"#
        #expect(DoubanRating.parseScore(Data(json.utf8)) == DoubanRating.Score(value: 9.4, count: 2238783))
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
