import Foundation
import Testing
@testable import TVCore

struct TMDBMatchTests {
    @Test func episodeNumbersFromSourceNames() {
        #expect(TMDBMatch.episodeNumber("第05集") == 5)
        #expect(TMDBMatch.episodeNumber("EP12") == 12)
        #expect(TMDBMatch.episodeNumber("[1.18GB] S01E41.mkv") == 41)
        #expect(TMDBMatch.episodeNumber("07") == 7)
        #expect(TMDBMatch.episodeNumber("1080P") == nil)
        // #9968: a codec is no episode, an episode beside it still is.
        #expect(TMDBMatch.episodeNumber("Encore.(2019).2160p.WEB-DL.DV.HDR.H.265.mkv") == nil)
        #expect(TMDBMatch.episodeNumber("Show.2160p.H.265.AAC.07.mkv") == 7)
        #expect(TMDBMatch.episodeNumber("265.mkv") == 265)
        #expect(TMDBMatch.episodeNumber("HD中字") == nil)
        #expect(TMDBMatch.episodeNumber("20251220主题纯享") == nil)
        #expect(TMDBMatch.episodeNumber("第20251220期") == nil)
        #expect(TMDBMatch.episodeNumber("2024 第3集") == 3)
        #expect(TMDBMatch.episodeNumber("4K 第2集") == 2)
        // An extension, codec or frame rate is no episode number (#4096).
        #expect(TMDBMatch.episodeNumber("4K.mp4【H-欢迎-来-I-餐馆】") == nil)
        #expect(TMDBMatch.episodeNumber("[26.9G]4KHQHDR60FPS_DTS & Atmos.mkv") == nil)
        #expect(TMDBMatch.episodeNumber("2160p 60fps") == nil)
        #expect(TMDBMatch.episodeNumber("H264 03.mp4") == 3)
        #expect(TMDBMatch.episodeNumber("05.mp4") == 5)
        // Nor is a size after the name.
        #expect(TMDBMatch.episodeNumber("2026.1080p中英字幕.mp4 [40G]") == nil)
        #expect(TMDBMatch.episodeNumber("第3集 700MB.mp4") == 3)
        // A drive file's folder note, and a season written in Chinese, don't hide or replace the file's number.
        let note = "【01 第一季（2022）全8集 4K】"
        #expect(TMDBMatch.episodeNumber("[4.8GB]04.mkv" + note) == 4)
        #expect(TMDBMatch.episodeNumber("[1.5GB]04-4K.mkv" + note) == 4)
        #expect(TMDBMatch.episodeNumber("[989MB]S01E04.mp4" + note) == 4)
        #expect(TMDBMatch.episodeNumber("4K.mkv" + note) == nil)
        #expect(TMDBMatch.episodeNumber("4K.mkv【第3集】") == 3)
        #expect(TMDBMatch.episodeNumber("第一季 04") == 4)
        #expect(TMDBMatch.episodeNumber("第三集 预告2") == nil)
    }

    @Test func tileNumberLeadsTheOneLineTile() {
        // Two lines: a short label under TMDB's title already reads as the number (#5087).
        #expect(TMDBMatch.tileNumber(28, name: "第28集", titled: true) == nil)
        // One line (the Apple TV player's Episodes tab): the label trails the title and is cut off (#11262).
        #expect(TMDBMatch.tileNumber(28, name: "第28集", titled: true, oneLine: true) == 28)
        // Without a TMDB title the label itself leads, on one line as on two.
        #expect(TMDBMatch.tileNumber(28, name: "第28集", titled: false, oneLine: true) == nil)
        // A name that says no number, and no number at all, as before.
        #expect(TMDBMatch.tileNumber(28, name: "HD中字", titled: true, oneLine: true) == 28)
        #expect(TMDBMatch.tileNumber(nil, name: "第28集", titled: true, oneLine: true) == nil)
    }

    @Test func referencesFromPastedLinks() {
        // #10882: a link names the work exactly, where a title search could not.
        #expect(TMDBMatch.reference("https://www.themoviedb.org/movie/550-fight-club") == .init(mediaType: .movie, id: 550))
        #expect(TMDBMatch.reference("https://www.themoviedb.org/tv/1396-breaking-bad/season/2") == .init(mediaType: .tv, id: 1396, season: 2))
        #expect(TMDBMatch.reference("https://www.themoviedb.org/en/tv/1396") == .init(mediaType: .tv, id: 1396))
        #expect(TMDBMatch.reference("movie/550") == .init(mediaType: .movie, id: 550))
        #expect(TMDBMatch.reference("tmdb:tv:1396") == .init(mediaType: .tv, id: 1396))
        // A bare number could be a movie, a series or a Douban subject: no guess.
        #expect(TMDBMatch.reference("550") == nil)
        #expect(TMDBMatch.reference("https://movie.douban.com/subject/1292052/") == nil)
        #expect(TMDBMatch.reference("https://www.themoviedb.org/person/287-brad-pitt") == nil)
        #expect(TMDBMatch.reference("https://www.themoviedb.org/movie/0") == nil)
        #expect(TMDBMatch.reference("") == nil)
    }

    private func details(season: Int, episodes: Int, from first: Int = 1, seasons: [(Int, Int)]) throws -> TMDBMatch.Details {
        let list = (first..<first + episodes).map { #"{"number":\#($0),"name":"E\#($0)","overview":"","still":null,"airDate":null,"runtime":45,"rating":null}"# }
        let summaries = seasons.map { #"{"number":\#($0.0),"name":"S\#($0.0)","episodeCount":\#($0.1),"year":null,"poster":null}"# }
        let json = #"""
        {"mediaType":"tv","id":1,"name":"X","originalName":"X","tagline":"","overview":"","year":2020,"date":"2020-01-01","genres":[],
         "runtime":45,"rating":null,"voteCount":0,"countries":[],"status":null,"poster":null,"backdrop":null,"logo":null,"cast":[],"crew":[],
         "networks":[],"seasons":[\#(summaries.joined(separator: ","))],
         "season":{"number":\#(season),"name":"S","overview":"","poster":null,"year":null,"episodes":[\#(list.joined(separator: ","))]},
         "link":"https://www.themoviedb.org/tv/1"}
        """#
        return try JSONDecoder().decode(TMDBMatch.Details.self, from: Data(json.utf8))
    }

    @Test func episodesLineUpByNumberOrPosition() throws {
        let value = try details(season: 2, episodes: 10, seasons: [(1, 12), (2, 10)])
        // Numbered names, with a trailer that has none.
        #expect(value.episodes(for: ["第01集", "第02集", "预告", "第03集"], numbering: .season).map { $0?.number } == [1, 2, nil, 3])
        // No numbers: by position.
        #expect(value.episodes(for: ["HD中字", "HD国语"], numbering: .season).map { $0?.number } == [1, 2])
        // Counting on from season 1 (12 episodes): 第13集 is season 2's first.
        #expect(value.episodes(for: ["第13集", "第14集"], numbering: .absolute).map { $0?.number } == [1, 2])
        // Numbers past the season that fit once season 1 is taken off.
        #expect(value.episodes(for: ["第13集", "第22集"], numbering: .season).map { $0?.number } == [1, 10])
        // TMDB's season holds two of the source's: 第01集 is its 6th episode. 第08集 doesn't fit after the offset (13 > 10),
        // so it is TMDB's own number.
        #expect(value.episodes(for: ["第01集", "第05集", "第08集"], numbering: .season, offset: 5).map { $0?.number } == [6, 10, 8])
        // #11842: one episode listed twice (02 beside 02临时) keeps the line by number, so the copy
        // is episode 2 and 03 stays episode 3, instead of position shifting both a title along.
        #expect(value.episodes(for: ["01_4K [554MB]", "02_4K [509MB]", "02_4K临时 [510MB]", "03_4K [616MB]"], numbering: .season).map { $0?.number } == [1, 2, 2, 3])
        // Parts of each episode (第6期上, 第6期下, …) still line up with none of TMDB's.
        #expect(value.episodes(for: ["第1期上", "第1期下", "第2期上", "第2期下"], numbering: .season).map { $0?.number } == [nil, nil, nil, nil])
    }

    /// #11599: an episode counted on across seasons is skipped in the season it is in, by the number TMDB gives it there.
    @Test func aRunningEpisodeNumberFindsItsSeason() throws {
        typealias Media = PlaybackSkipLookup.Media
        let seasons = [(1, 61), (2, 16), (3, 15)]
        func match(_ season: Int) -> TMDBMatch.Match {
            .init(mediaType: .tv, id: 1, season: season, numbering: .season, offset: nil, confidence: 1, unmatched: "")
        }
        let first = try details(season: 1, episodes: 61, seasons: seasons)
        let other = try #require(Media.otherSeason(of: match(1), details: first, episodeName: "80_4K [2.00GB]"))
        #expect(other.season == 3)
        // TMDB counts on as well (One Piece), or starts each season at 1.
        #expect(Media(match: other, details: try details(season: 3, episodes: 15, from: 78, seasons: seasons), episodeName: "80", duration: 1)?.episode == 80)
        #expect(Media(match: other, details: try details(season: 3, episodes: 15, seasons: seasons), episodeName: "80", duration: 1)?.episode == 3)
        // In the matched season, one past its end, or with a season missing: nothing to go by.
        #expect(Media.otherSeason(of: match(1), details: first, episodeName: "61") == nil)
        #expect(Media.otherSeason(of: match(2), details: try details(season: 2, episodes: 16, seasons: seasons), episodeName: "第17集") == nil)
        #expect(Media.otherSeason(of: match(1), details: try details(season: 1, episodes: 61, seasons: [(1, 61), (3, 15)]), episodeName: "80") == nil)
    }

    @Test func storeKeepsChoicesAndExpiresAnswers() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = TMDBMatchStore(database: LookupDatabase.open(url: folder.appending(path: "c.sqlite")), choicesURL: folder.appending(path: "p.json"))
        let answer = TMDBMatch.Answer(status: .notFound, match: nil, season: nil, numbering: .season, unmatched: "", candidates: [], details: nil)
        let now = Date()
        await store.save(answer, for: "a|1", now: now)
        #expect(await store.answer(for: "a|1", now: now.addingTimeInterval(3600)) == answer)
        #expect(await store.answer(for: "a|1", now: now.addingTimeInterval(2 * 86400)) == nil)
        // Downloads still show what was found, however old.
        #expect(await store.kept(for: "a|1") == answer)
        #expect(await store.kept(for: "z|1") == nil)
        // Newer details for a match replace the old ones but keep when the match was saved.
        let matched = TMDBMatch.Answer(status: .matched, match: nil, season: 2, numbering: .season, unmatched: "", candidates: [],
                                       details: try details(season: 2, episodes: 8, seasons: [(2, 10)]))
        await store.save(matched, for: "b|1", now: now)
        let updated = await store.update(try details(season: 2, episodes: 9, seasons: [(2, 10)]), for: "b|1")
        #expect(updated?.details?.season?.episodes.count == 9)
        #expect(await store.answer(for: "b|1", now: now.addingTimeInterval(3600))?.details?.season?.episodes.count == 9)
        #expect(await store.answer(for: "b|1", now: now.addingTimeInterval(8 * 86400)) == nil)
        #expect(await store.update(try details(season: 2, episodes: 9, seasons: [(2, 10)]), for: "a|1") == nil)
        await store.choose(.work(.tv, 7, season: 2), for: "a|1")
        let reopened = TMDBMatchStore(database: LookupDatabase.open(url: folder.appending(path: "c.sqlite")), choicesURL: folder.appending(path: "p.json"))
        #expect(await reopened.choice(for: "a|1") == .work(.tv, 7, season: 2))
    }

}
