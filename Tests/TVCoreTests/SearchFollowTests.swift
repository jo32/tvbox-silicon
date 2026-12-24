import Foundation
import Testing
@testable import TVCore

struct SearchFollowTests {
    private func details(type: TMDBMatch.MediaType = .tv, id: Int = 40) throws -> TMDBMatch.Details {
        let json = #"""
        {"mediaType":"\#(type.rawValue)","id":\#(id),"name":"The Show","originalName":"Original Show",
         "tagline":"","overview":"A story","year":2020,"date":"2020-01-01","genres":[],
         "genreItems":[{"id":18,"name":"Drama"}],"runtime":45,"rating":8,"voteCount":10,"countries":[],
         "status":null,"poster":"https://example.com/poster.jpg","backdrop":null,"logo":null,
         "cast":[],"crew":[],"networks":[],"seasons":[],"season":null,
         "link":"https://www.themoviedb.org/\#(type.rawValue)/\#(id)"}
        """#
        return try JSONDecoder().decode(TMDBMatch.Details.self, from: Data(json.utf8))
    }

    private func answer(_ details: TMDBMatch.Details, status: TMDBMatch.Status = .matched,
                        matchedID: Int? = nil) -> TMDBMatch.Answer {
        let match = TMDBMatch.Match(mediaType: details.mediaType, id: matchedID ?? details.id, season: 1,
                                    numbering: .season, offset: nil, confidence: 1, unmatched: "")
        return TMDBMatch.Answer(status: status, match: match, season: 1, numbering: .season,
                                unmatched: "", candidates: [], details: details)
    }

    @Test func onlyConfirmedSeriesUseTheCalendarIdentity() throws {
        let value = try details()
        let item = try #require(SearchFollow.item(details: value, choice: nil, answer: answer(value)))
        #expect(item.key == "tv:40")
        #expect(item.name == value.name)
        #expect(item.poster == value.poster)
        #expect(item.genreIDs == [18])
        #expect(item.date == "2020-01-01")
        #expect(SearchFollow.item(details: value, choice: nil, answer: nil) == nil)
        #expect(SearchFollow.item(details: value, choice: nil, answer: answer(value, status: .ambiguous)) == nil)
        #expect(SearchFollow.item(details: value, choice: nil, answer: answer(value, status: .notFound)) == nil)
        #expect(SearchFollow.item(details: value, choice: nil, answer: answer(value, matchedID: 41)) == nil)
        let movie = try details(type: .movie)
        #expect(SearchFollow.item(details: movie, choice: nil, answer: answer(movie)) == nil)
    }

    @Test func explicitChoiceWinsOverAnyCachedMatch() throws {
        let value = try details()
        #expect(SearchFollow.item(details: value, choice: .some(.none), answer: answer(value)) == nil)
        #expect(SearchFollow.item(details: value, choice: .work(.tv, 41, season: 1), answer: answer(value)) == nil)
        #expect(SearchFollow.item(details: value, choice: .work(.movie, 40, season: nil), answer: answer(value)) == nil)
        #expect(SearchFollow.item(details: value, choice: .work(.tv, 40, season: 2), answer: nil)?.id == 40)
        #expect(SearchFollow.item(details: nil, choice: .work(.tv, 40, season: 2), answer: nil) == nil)
    }
}
