import Foundation
import Testing
@testable import TVCore

struct TMDBMatchTests {
    // A drive line whose file names only partly parse still gets picture tiles, as on Discover's page (#6537);
    // a single episode, nothing lined up, or no picture keeps the small chips.
    @Test func episodeTilesNeedOnlyOneLinedUpEpisode() {
        #expect(TMDBMatch.showsEpisodeTiles(itemCount: 12, mappedCount: 3, hasPicture: true))
        #expect(TMDBMatch.showsEpisodeTiles(itemCount: 2, mappedCount: 2, hasPicture: true))
        #expect(!TMDBMatch.showsEpisodeTiles(itemCount: 1, mappedCount: 1, hasPicture: true))
        #expect(!TMDBMatch.showsEpisodeTiles(itemCount: 12, mappedCount: 0, hasPicture: true))
        #expect(!TMDBMatch.showsEpisodeTiles(itemCount: 12, mappedCount: 3, hasPicture: false))
    }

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

    // A title with a quality note in brackets reads as a different work than the same title bare, so the poster wall
    // and TMDB's artwork never came (#5397). The note goes, the title stays.
    @Test func aLookupTitleDropsBracketNotes() {
        #expect(TMDBMatch.lookupTitle("青春共体（臻彩）") == "青春共体")
        #expect(TMDBMatch.lookupTitle("非常律师禹英禑(2022)") == "非常律师禹英禑")
        // Nothing that names a work is left without the notes: the name is looked up whole, as before.
        #expect(TMDBMatch.lookupTitle("[4.8GB]E13.mp4【两京十五日】") == "[4.8GB]E13.mp4【两京十五日】")
        #expect(TMDBMatch.lookupTitle("【两京十五日】") == "【两京十五日】")
        #expect(TMDBMatch.lookupTitle("【4K】S01E01") == "【4K】S01E01")
        #expect(TMDBMatch.lookupTitle("The Body (2026)") == "The Body")
        #expect(TMDBMatch.lookupTitle("钢铁少女团") == "钢铁少女团")
        #expect(TMDBMatch.lookupTitle("[国语] 球状闪电") == "球状闪电")
        // #1671: every part in brackets, and only when it was posted left outside them.
        #expect(TMDBMatch.lookupTitle("【电影】【奥德赛 The Odyssey】【4K】【纯净无广】✅ 9天前") == "奥德赛 The Odyssey")
        #expect(TMDBMatch.lookupTitle("【4K HDR】【心诉】昨天更新") == "心诉")
        // Nothing in the brackets names a work, or the days are the title's own.
        #expect(TMDBMatch.lookupTitle("【电影】【4K】3小时前") == "【电影】【4K】3小时前")
        #expect(TMDBMatch.lookupTitle("【4K】昨天的故事") == "昨天的故事")
    }

    private func details(season: Int, episodes: Int, seasons: [(Int, Int)]) throws -> TMDBMatch.Details {
        let list = (1...episodes).map { #"{"number":\#($0),"name":"E\#($0)","overview":"","still":null,"airDate":null,"runtime":45,"rating":null}"# }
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

    /// #9437: a title page says how many episodes the series has, over all its seasons, whichever season it is on.
    @Test func totalEpisodesCountsEveryNumberedSeason() throws {
        #expect(try details(season: 1, episodes: 2, seasons: [(1, 16)]).totalEpisodes == 16)
        #expect(try details(season: 2, episodes: 2, seasons: [(1, 12), (2, 10)]).totalEpisodes == 22)
        // Specials don't count, and TMDB may give no count at all.
        #expect(try details(season: 1, episodes: 2, seasons: [(0, 5), (1, 12)]).totalEpisodes == 12)
        #expect(try details(season: 1, episodes: 2, seasons: [(0, 5), (1, 0)]).totalEpisodes == 0)
        #expect(try details(season: 1, episodes: 2, seasons: []).totalEpisodes == 0)
    }

    /// #9446: the player's title takes the episode's title only from the season being watched.
    @Test func episodeTitleComesFromTheSameSeason() throws {
        let value = try details(season: 2, episodes: 10, seasons: [(1, 12), (2, 10)])
        let files = ["Show.S02E01.mkv", "Show.S02E02.mkv"]
        #expect(value.episodeTitle(at: 1, of: files, line: "4K", numbering: .season) == "E2")
        #expect(value.episodeTitle(at: 1, of: ["Show.S01E01.mkv", "Show.S01E02.mkv"], line: "4K", numbering: .season) == nil)
        #expect(value.episodeTitle(at: 0, of: ["第1集", "第2集"], line: "第3季", numbering: .season) == nil)
        #expect(value.episodeTitle(at: 0, of: ["第1集", "第2集"], line: "第2季", numbering: .season) == "E1")
        #expect(value.episodeTitle(at: 5, of: files, line: "4K", numbering: .season) == nil)
        #expect(TMDBMatch.isPlaceholderTitle("第 5 集"))
        #expect(!TMDBMatch.isPlaceholderTitle("Ozymandias"))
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
    }

    /// One line's names line up and another's don't: the other takes the same episodes by number (#8564).
    @Test func aLineThatDoesNotLineUpTakesAnotherLinesEpisodes() throws {
        let value = try details(season: 1, episodes: 10, seasons: [(1, 10)])
        let good = ["第01集", "第02集", "第03集", "花絮"]
        // Every episode in two sizes: nothing lines up by itself, as before.
        let copies = ["S01E01.2160p.mkv", "S01E01.1080p.mkv", "S01E02.2160p.mkv", "S01E02.1080p.mkv", "S01E03.2160p.mkv", "S01E03.1080p.mkv"]
        #expect(value.episodes(for: copies, numbering: .season).allSatisfy { $0 == nil })
        let known = value.numberedEpisodes(in: [copies, good], numbering: .season)
        #expect(known.mapValues(\.number) == [1: 1, 2: 2, 3: 3])
        #expect(value.episodes(for: copies, sharing: known).map { $0?.number } == [1, 1, 2, 2, 3, 3])
        // Not a part, an extra, another season's, an episode no line knows, or a name that states no number.
        let others = ["第1期上.mp4", "第2期（下）.mp4", "第1集 花絮.mp4", "S02E01.mkv", "S01E09.mkv", "4K.mkv", "01.mkv"]
        #expect(value.episodes(for: others, sharing: known).allSatisfy { $0 == nil })
        // 中字 (Chinese subtitles) is no part.
        #expect(value.episodes(for: ["第02集中字", "第02集 中英字幕"], sharing: known).map { $0?.number } == [2, 2])
        // No line lined up by number: nothing to share.
        #expect(value.numberedEpisodes(in: [copies, ["HD中字", "HD国语"]], numbering: .season).isEmpty)
        #expect(value.episodes(for: copies, sharing: [:]).allSatisfy { $0 == nil })
        // By the source's own number, where TMDB's season starts before it.
        let shifted = value.numberedEpisodes(in: [good], numbering: .season, offset: 5)
        #expect(value.episodes(for: copies, sharing: shifted).map { $0?.number } == [6, 6, 7, 7, 8, 8])
    }

    /// A variety show's parts and extra cuts, newest first: no TMDB episode is the 2nd in that list (#1577).
    @Test func partsOfEpisodesGetNoEpisodeByPosition() throws {
        let value = try details(season: 1, episodes: 10, seasons: [(1, 10)])
        let names = ["[7.2GB]2026-11-19 第6期下.mp4", "[7.2GB]2026-11-19 第6期上.mp4", "[3.7GB]2026-11-13 抢鲜版.mp4",
                     "[3.2GB]2026-11-13 加更版.mp4", "[6.1GB]2026-11-12 第5期下.mp4", "[5.8GB]2026.11.12_第5期（上）_4K.mp4"]
        #expect(value.episodes(for: names, numbering: .season).allSatisfy { $0 == nil })
        // Names that give no episode at all still go by position, and two copies of one episode still go by number.
        #expect(value.episodes(for: ["HD中字", "HD国语", "蓝光"], numbering: .season).map { $0?.number } == [1, 2, 3])
        #expect(value.episodes(for: ["第01集", "第02集", "第03集", "第04集", "第05集", "第05集"], numbering: .season)
            .map { $0?.number } == [1, 2, 3, 4, 5, 5])
        #expect(TMDBMatch.statedEpisodeNumber("[7.2GB]2026-11-19 第6期上.mp4") == 6)
        #expect(TMDBMatch.statedEpisodeNumber("[3.2GB]2026-11-13 加更版.mp4") == nil)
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

    @Test func historyReusesOnlyEligibleWatchNowMatches() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = TMDBMatchStore(database: LookupDatabase.open(url: folder.appending(path: "c.sqlite")), choicesURL: folder.appending(path: "p.json"))
        let now = Date()
        let key = TMDBMatchStore.key(source: "a", video: "1")
        let heroKey = TMDBMatchStore.watchNowKey(for: key)
        #expect(heroKey == "watchnow|a|1") // Existing cache rows remain readable.
        let hero = try details(season: 1, episodes: 2, seasons: [(1, 2)])
        let page = try details(season: 2, episodes: 3, seasons: [(2, 3)])
        await store.save(TMDBMatch.Answer(status: .matched, match: nil, season: 1, numbering: .season,
                                         unmatched: "", candidates: [], details: hero),
                         for: heroKey, now: now.addingTimeInterval(-8 * 86400))
        // Kept artwork survives lookup expiry, but never crosses source or video identities.
        #expect(await store.watchNowMatch(for: key, allowsHeroFallback: true, now: now).details == hero)
        #expect(await store.watchNowMatch(for: key, allowsHeroFallback: false, now: now).details == nil)
        #expect(await store.watchNowMatch(for: "b|1", allowsHeroFallback: true, now: now).details == nil)
        #expect(await store.watchNowMatch(for: "a|2", allowsHeroFallback: true, now: now).details == nil)

        let noMatch = TMDBMatch.Answer(status: .notFound, match: nil, season: nil, numbering: .season,
                                       unmatched: "", candidates: [], details: nil)
        await store.save(noMatch, for: key, now: now)
        #expect(await store.watchNowMatch(for: key, allowsHeroFallback: true, now: now).details == nil)
        #expect(await store.watchNowMatch(for: key, allowsHeroFallback: true, now: now.addingTimeInterval(2 * 86400)).details == hero)
        await store.save(TMDBMatch.Answer(status: .matched, match: nil, season: 2, numbering: .season,
                                         unmatched: "", candidates: [], details: page), for: key, now: now)
        #expect(await store.watchNowMatch(for: key, allowsHeroFallback: true, now: now).details == page)

        await store.choose(.some(.none), for: key)
        let rejected = await store.watchNowMatch(for: key, allowsHeroFallback: true, now: now)
        #expect(rejected.choice == .some(.none))
        #expect(rejected.details == nil)
        await store.choose(.work(.tv, 7, season: 2), for: key)
        let chosen = await store.watchNowMatch(for: key, allowsHeroFallback: true, now: now)
        #expect(chosen.choice == .work(.tv, 7, season: 2))
        #expect(chosen.details == nil)
    }

    @Test func labeledAIAndShortDramasAreSkipped() {
        func request(_ title: String, remarks: String = "", category: String?) -> TMDBMatch.Request {
            var value = TMDBMatch.Request(video: Video(id: "1", name: title, remarks: remarks, category: category))
            value.category = category
            return value
        }
        #expect(TMDBMatch.labeledNotOnTMDB(request("x", category: "漫剧")))
        #expect(TMDBMatch.labeledNotOnTMDB(request("x", category: "爽文短剧")))
        #expect(TMDBMatch.labeledNotOnTMDB(request("x", category: "动作片,AI")))
        #expect(TMDBMatch.labeledNotOnTMDB(request("x", category: "AI短剧")))
        #expect(TMDBMatch.labeledNotOnTMDB(request("异变", remarks: "AI生成", category: "动作片")))
        #expect(!TMDBMatch.labeledNotOnTMDB(request("AI创世者", category: "科幻片")))
        #expect(!TMDBMatch.labeledNotOnTMDB(request("异变：辐射", remarks: "更新HD", category: "动作片")))
        #expect(!TMDBMatch.labeledNotOnTMDB(request("x", category: "Mountain,Drama")))
    }

    @Test func musicAndSourcesThatSaySoAreSkipped() {
        func site(_ yingxia: [String: JSONValue]) -> Site { Site(key: "k", name: "n", type: 3, api: "https://example.com/a.js", raw: ["yingxia": .object(yingxia)]) }
        #expect(TMDBMatch.skipsSource(recommended: site(["tmdb": .bool(false)]), api: ""))
        #expect(!TMDBMatch.skipsSource(recommended: site([:]), api: ""))
        #expect(TMDBMatch.skipsSource(key: "MTV1", api: "csp_MusicGuard"))
        #expect(TMDBMatch.skipsSource(key: "q", api: "https://x/music.js"))
        #expect(!TMDBMatch.skipsSource(key: "Bili", api: "csp_BiliGuard"))
        #expect(!TMDBMatch.skipsSource(key: "光影", api: "csp_T4Guard"))
        // Audio-only spiders serve nothing TMDB lists either (#1240).
        #expect(TMDBMatch.skipsSource(key: "q", api: "csp_TingShu"))
        #expect(TMDBMatch.skipsSource(key: "q", api: "csp_XiMaLaYa"))
        #expect(TMDBMatch.skipsSource(key: "q", api: "csp_AudioBook"))
        #expect(TMDBMatch.skipsSource(key: "q", api: "csp_Tingshu275Guard"))
        // A source named for listening, on a video spider, is still looked up: names are never read.
        #expect(!TMDBMatch.skipsSource(key: "有声小说", api: "csp_XBPQ"))
    }

    @Test func progressLinesDecode() throws {
        let decode = { (line: String) in try JSONDecoder().decode(TMDBMatch.Event.self, from: Data(line.utf8)).step }
        #expect(try decode(#"{"type":"progress","step":"search","query":"庆余年"}"#) == .searching("庆余年"))
        #expect(try decode(#"{"type":"progress","step":"details","name":"庆余年","year":2019}"#) == .checking("庆余年", 2019))
        #expect(try decode(#"{"type":"progress","step":"novel"}"#) == nil)
    }
}

/// A tile says the episode's number once: beside TMDB's title over a long file name, or where the name has none (#5087).
@Test func tileNumberIsSaidWhereTheNameDoesNot() {
    #expect(TMDBMatch.tileNumber(1, name: "[Group] Grand Blue Dreaming S2 [01][1080p][HEVC].mkv", titled: true) == 1)
    #expect(TMDBMatch.tileNumber(3, name: "4K HDR", titled: true) == 3)
    #expect(TMDBMatch.tileNumber(3, name: "4K HDR", titled: false) == 3)
    // The name already reads as the number.
    for name in ["第1集", "01", "EP01", "第一集"] { #expect(TMDBMatch.tileNumber(1, name: name, titled: true) == nil, "\(name)") }
    // Without TMDB's title the name leads, and it has the number.
    #expect(TMDBMatch.tileNumber(1, name: "Some.Show.S01E01.2160p.mkv", titled: false) == nil)
    #expect(TMDBMatch.tileNumber(nil, name: "4K HDR", titled: true) == nil)
    #expect(TMDBMatch.tileNumber(0, name: "4K HDR", titled: true) == nil)
}
