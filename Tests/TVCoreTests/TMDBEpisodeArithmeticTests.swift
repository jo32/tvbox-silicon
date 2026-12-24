import Foundation
import Testing
@testable import TVCore

struct TMDBEpisodeArithmeticTests {
    private func details(season: Int, earlier: [(number: Int, count: Int)]) throws -> TMDBMatch.Details {
        let summaries = earlier.map { #"{"number":\#($0.number),"name":"Fixture","episodeCount":\#($0.count)}"# }
        let text = #"""
        {"mediaType":"tv","id":1,"name":"Fixture","originalName":"Fixture","tagline":"","overview":"","genres":[],
         "voteCount":0,"countries":[],"cast":[],"crew":[],"networks":[],
         "seasons":[\#(summaries.joined(separator: ","))],
         "season":{"number":\#(season),"name":"Fixture","overview":"","episodes":[
          {"number":1,"name":"Fixture 1","overview":""},
          {"number":2,"name":"Fixture 2","overview":""}]},
         "link":"https://example.invalid/fixture"}
        """#
        return try JSONDecoder().decode(TMDBMatch.Details.self, from: Data(text.utf8))
    }

    @Test func overflowingOffsetDoesNotInventAnEpisodeMapping() throws {
        let value = try details(season: 1, earlier: [])
        #expect(value.episodes(for: ["第1集", "第2集"], numbering: .season, offset: Int.max).allSatisfy { $0 == nil })
        #expect(value.episodes(for: ["第1集", "第2集"], numbering: .season, offset: 1).map { $0?.number } == [2, 2])
    }

    @Test func overflowingPreviousSeasonTotalDoesNotReturnWrongEpisodes() throws {
        let value = try details(season: 3, earlier: [(1, Int.max), (2, 1)])
        #expect(value.episodes(for: ["第1集", "第2集"], numbering: .absolute).allSatisfy { $0 == nil })
    }

    @Test func overflowingAbsoluteSubtractionDoesNotReturnWrongEpisodes() throws {
        let invalid = try details(season: 2, earlier: [(1, Int.min)])
        #expect(invalid.episodes(for: ["第1集", "第2集"], numbering: .absolute).allSatisfy { $0 == nil })
        let valid = try details(season: 2, earlier: [(1, 12)])
        #expect(valid.episodes(for: ["第13集", "第14集"], numbering: .absolute).map { $0?.number } == [1, 2])
        #expect(valid.episodes(for: ["第13集", "第14集"], numbering: .season).map { $0?.number } == [1, 2])
    }
}
