import Foundation
import Testing
@testable import TVCore

/// Real names from the danmaku reports (#3022, #3379, #6876, #7179, #7420, #1532) against a small catalog shaped like the
/// services' answers: how many find the right episode, and that none finds a wrong one.
struct DanmakuNameCase: Sendable {
    let video: String
    let episode: String
    /// The catalog work and episode it must land on; nil: it must find nothing.
    let work: String?
    let track: String?
    var hint: DanmakuQuery.Hint? = nil
}

enum DanmakuNameTable {
    static let catalog: [(anime: CatalogDanmakuAnime, episodes: [CatalogDanmakuEpisode])] = [
        work("1", "长安二十四计(2025)", 1...40),
        work("2", "谷雨", 1...36),
        (CatalogDanmakuAnime(id: "3", title: "现在就出发 第四季"), [
            CatalogDanmakuEpisode(id: "3-1a", title: "第1期上：出发"), CatalogDanmakuEpisode(id: "3-1b", title: "第1期下：出发"),
            CatalogDanmakuEpisode(id: "3-2a", title: "第2期上")]),
        (CatalogDanmakuAnime(id: "4", title: "消失的人(2026)"), [CatalogDanmakuEpisode(id: "4-1", title: "消失的人")]),
        (CatalogDanmakuAnime(id: "5", title: "遮天剧场版 背棺战王腾"), [CatalogDanmakuEpisode(id: "5-1", title: "正片")]),
        work("6", "庆余年", 1...46),
        work("7", "庆余年 第二季", 1...36),
        work("8", "我在缅北当高管", 1...80),
        work("9", "鉴定", 1...24),
        work("10", "Doctor X:白色黑手党时代", 1...10),
        (CatalogDanmakuAnime(id: "11", title: "喜人奇妙夜 第二季"), [
            CatalogDanmakuEpisode(id: "11-5a", title: "第5期上"), CatalogDanmakuEpisode(id: "11-5b", title: "第5期下")]),
        work("12", "绝命毒师 第5季", 1...16),
        work("13", "信号", 1...16),
        work("14", "大事件", 1...30),
        (CatalogDanmakuAnime(id: "15", title: "泥面人(2026)"), [CatalogDanmakuEpisode(id: "15-1", title: "正片")]),
        (CatalogDanmakuAnime(id: "16", title: "什么意思夫妇"), [CatalogDanmakuEpisode(id: "16-1", title: "正片")]),
        work("17", "第二个信号", 1...12),
        work("18", "测试剧", 1...12),
    ]

    static func work(_ id: String, _ title: String, _ numbers: ClosedRange<Int>) -> (anime: CatalogDanmakuAnime, episodes: [CatalogDanmakuEpisode]) {
        (CatalogDanmakuAnime(id: id, title: title), numbers.map { CatalogDanmakuEpisode(id: "\(id)-\($0)", title: "第\($0)集") })
    }

    static let cases: [DanmakuNameCase] = [
        // #3379
        .init(video: "长安二十四计", episode: "[6.5GB]The.Vendetta.of.An.2025.S01E17.2160p.HQ.WEB-DL.60fps.H.265.AAC.mp4【C 长安＠24！記】", work: "1", track: "1-17"),
        .init(video: "谷雨（臻彩）", episode: "[5.2GB]27.mkv【G-GUYUGM/4K SDR 高码率】", work: "2", track: "2-27"),
        .init(video: "现在就出发 第四季", episode: "[6.2GB]2026-10-10 第1期上.mkv【闲.在.4/S04.2026.2160p.60fps.WEB-DL.H265.10bit.FLAC.2.0】", work: "3", track: "3-1a"),
        .init(video: "消失的人", episode: "[33.6GB]2026.2160p.WEB-DL.HQ.H265.DV.10bit.60fps.FLAC-HIFI 2.0.7Audios.mkv【X 消失】", work: "4", track: "4-1"),
        .init(video: "遮天剧场版 背棺战王腾", episode: "[2.9GB]Shrounding.the.Heavens.Movie：Fighting.Against.Wang.Teng.with.Copper.Coffin.2026.2160p.WEB-DL.H.265.AAC.mp4【遮天！-剧场版】", work: "5", track: "5-1"),
        // #3022
        .init(video: "庆余年", episode: "第2季-01-4K", work: "7", track: "7-1"),
        .init(video: "庆余年第二季", episode: "第1集", work: "7", track: "7-1"),
        .init(video: "我在缅北当高管", episode: "[477MB]01.mp4", work: "8", track: "8-1"),
        .init(video: "我在缅北当高管", episode: "第4集", work: "8", track: "8-4"),
        // #7420
        .init(video: "鉴定", episode: "15. 小山主动找徐子淇取样", work: "9", track: "9-15"),
        .init(video: "鉴定", episode: "15", work: "9", track: "9-15"),
        // #1532
        .init(video: "Doctor X:白色黑手党时代", episode: "【6】五月的证人", work: "10", track: "10-6"),
        .init(video: "喜人奇妙夜2", episode: "[7.1GB]20251024期 第5期上：老友回归！孟子义爆笑拍灯 4K.mp4【X-喜人奇妙夜 第2季】", work: "11", track: "11-5a",
              hint: .init(title: "喜人奇妙夜", isMovie: false, season: 2, year: nil)),
        .init(video: "绝命毒师第五季", episode: "第1集", work: "12", track: "12-1"),
        // #7179
        .init(video: "信号", episode: "Signal.2016.S01E01.1080p.NF.WEB-DL.H.264.DDP2.0", work: "13", track: "13-1"),
        // #6876
        .init(video: "大事件", episode: "1", work: "14", track: "14-1"),
        .init(video: "什么意思夫妇", episode: "高清", work: "16", track: "16-1"),
        .init(video: "第二个信号", episode: "第4集", work: "17", track: "17-4"),
        .init(video: "泥面人", episode: "[11.7GB]Clayface.2026.2160p.AMZN.WEB-DL.H265.DDP5.1.mkv【泥面人】", work: "15", track: "15-1"),
        // #9654: a release group's files.
        .init(video: "谷雨", episode: "[Group][Rain Name S1][17][1080P][BDRip][HEVC-10bit][FLAC]", work: "2", track: "2-17"),
        .init(video: "谷雨", episode: "[Group] Rain Name - 18 [1280x720 x264 AAC].mp4", work: "2", track: "2-18"),
        .init(video: "庆余年", episode: "[Group][Joy Name S2][03v2][1080P].mkv", work: "7", track: "7-3"),
        // More spellings of the same episodes.
        .init(video: "长安二十四计", episode: "E17", work: "1", track: "1-17"),
        .init(video: "长安二十四计", episode: "EP17", work: "1", track: "1-17"),
        .init(video: "长安二十四计", episode: "第十七集", work: "1", track: "1-17"),
        .init(video: "庆余年", episode: "2-01", work: "7", track: "7-1"),
        .init(video: "庆余年", episode: "S02E03", work: "7", track: "7-3"),
        .init(video: "庆余年", episode: "第1集", work: "6", track: "6-1"),
        // Must find nothing: no wrong season, no extras, no guess.
        .init(video: "测试剧", episode: "预告", work: nil, track: nil),
        .init(video: "测试剧", episode: "S02E03", work: nil, track: nil),
        .init(video: "测试剧", episode: "第2季-01", work: nil, track: nil),
        .init(video: "测试剧", episode: "花絮 01", work: nil, track: nil),
        .init(video: "测试剧", episode: "[1.2GB]1080P.mkv", work: nil, track: nil, hint: .init(title: "测试剧", isMovie: false, season: 1, year: nil)),
        .init(video: "庆余年", episode: "第99集", work: nil, track: nil),
        .init(video: "测试剧", episode: "[Group][Test Name S2][03][1080P].mkv", work: nil, track: nil),
        .init(video: "测试剧", episode: "[Group][Test Name][03][04][1080P].mkv", work: nil, track: nil),
    ]

    /// The episode the old path (names sent as they are) finds, as "work/track", or nil.
    static func raw(_ item: DanmakuNameCase) -> (work: String, track: String)? {
        resolve(video: item.video, episode: item.episode, year: nil)
    }

    static func resolve(video: String, episode: String, year: String?) -> (work: String, track: String)? {
        guard let anime = CatalogDanmakuMatcher.anime(title: video, year: year, in: catalog.map(\.anime)),
              let episodes = catalog.first(where: { $0.anime.id == anime.id })?.episodes,
              let track = CatalogDanmakuMatcher.episode(name: episode, seriesTitle: anime.title, in: episodes) else { return nil }
        return (anime.id, track.id)
    }

    static func context(_ item: DanmakuNameCase) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com/sub")!, sourceKey: "s", sourceName: "S", videoID: "v",
                               videoName: item.video, episodeID: "e", episodeName: item.episode, episodeFlag: "f")
    }

    /// The episode found once the names are read (`DanmakuQuery`).
    static func normalized(_ item: DanmakuNameCase) -> (work: String, track: String)? {
        let raw = context(item)
        let asked = DanmakuQuery(raw, hint: item.hint).context(raw)
        return resolve(video: asked.videoName, episode: asked.episodeName, year: asked.year)
    }
}

/// Before this table's names were read (main at 78d9c1239): 9 of 25 found their episode, none a wrong one. Now all 25,
/// still none wrong.
@Test func danmakuNameTableFindsEveryEpisodeAndNoWrongOne() {
    var right = 0, wrong: [String] = [], missed: [String] = [], expected = 0
    for item in DanmakuNameTable.cases {
        let found = DanmakuNameTable.normalized(item)
        if item.track != nil { expected += 1 }
        if let found, found.track == item.track { right += 1 }
        else if let found { wrong.append("\(item.video) · \(item.episode) → \(found.track)") }
        else if item.track != nil { missed.append("\(item.video) · \(item.episode)") }
    }
    print("DANMAKU-TABLE normalized right=\(right)/\(expected) wrong=\(wrong.count) cases=\(DanmakuNameTable.cases.count)")
    #expect(wrong.isEmpty, "\(wrong)")
    #expect(missed.isEmpty, "\(missed)")
    #expect(right == expected)
}

@Test func danmakuNamesReadSeasonsEpisodesAndFilms() {
    let cases: [(String, Int?, Int?, Bool)] = [
        ("[6.5GB]The.Vendetta.of.An.2025.S01E17.2160p.HQ.WEB-DL.60fps.H.265.AAC.mp4【C 长安＠24！記】", 1, 17, false),
        ("第2季-01-4K", 2, 1, false), ("第二季第01集", 2, 1, false), ("2-01", 2, 1, false), ("EP01", nil, 1, false),
        ("E17", nil, 17, false), ("第十七集", nil, 17, false), ("[477MB]01.mp4", nil, 1, false), ("15. 小山主动找徐子淇取样", nil, 15, false),
        ("【6】五月的证人", nil, 6, false), ("Season 2 Episode 3", 2, 3, false),
        ("[11.7GB]Clayface.2026.2160p.AMZN.WEB-DL.H265.DDP5.1.mkv【泥面人】", nil, nil, true), ("正片", nil, nil, true), ("高清", nil, nil, true),
        // A release group's files (#9654).
        ("[Group][Name Returns S1][17][1080P][BDRip][HEVC-10bit][FLAC]", 1, 17, false), ("[Group][Name R_2][01][GB].mp4", nil, 1, false),
        ("[Group] Name R - 17 [1280x720 x264 AAC Sub(Cht,Jap)].mp4", nil, 17, false), ("[Group][Name][08v2][1080P].mkv", nil, 8, false),
        ("[Group] Name 2nd Season - 05 (1080p).mkv", 2, 5, false), ("【Group】【Name】【12】【1080P】.mkv", nil, 12, false),
        ("[Group][Name][01][02][1080P]", nil, nil, false), ("[Group][Name][1080P][BDRip]", nil, nil, false), ("[Group][Name][2026][1080P]", nil, nil, false),
        ("[Group][Name][NCOP][01][1080P]", nil, nil, false), ("[Group][Name][SP][01][1080P]", nil, nil, false),
        // No episode, no guess: quality, sizes, years, extras.
        ("1080P", nil, nil, false), ("2026", nil, nil, false), ("预告", nil, nil, false), ("SP1", nil, nil, false),
    ]
    for (name, season, episode, movie) in cases {
        let read = DanmakuNames.episode(name)
        #expect(read.season == season && read.episode == episode, "\(name): \(read)")
        #expect((read.movieName || (DanmakuNames.isFileName(name) && read.episode == nil && read.season == nil)) == movie, "\(name)")
    }
    #expect(DanmakuNames.episode("[6.2GB]2026-10-10 第1期上.mkv【闲.在.4/S04.2026.2160p】").part == "1")
    #expect(DanmakuNames.episode("第3集中字").part == "")
    #expect(DanmakuNames.title("庆余年第二季") == ("庆余年", 2))
    #expect(DanmakuNames.title("现在就出发 第四季") == ("现在就出发", 4))
    #expect(DanmakuNames.title("Breaking Bad Season 5") == ("Breaking Bad", 5))
    #expect(DanmakuNames.title("喜人奇妙夜2") == ("喜人奇妙夜2", nil))
    #expect(DanmakuNames.title("[4K]庆余年").title == "庆余年")
    #expect(CatalogDanmakuMatcher.sameWork("庆余年 第2季", "庆余年第二季"))
    #expect(CatalogDanmakuMatcher.sameWork("三体", "三体 第一季"))
    #expect(!CatalogDanmakuMatcher.sameWork("三体", "三体 第二季"))
    #expect(!CatalogDanmakuMatcher.sameWork("喜人奇妙夜2", "喜人奇妙夜 第二季"))
    for folder in ["Season 1", "S01", "4K", "第一季", "电视剧", "01"] { #expect(DanmakuNames.isGeneric(folder), "\(folder)") }
    for title in ["鉴定", "长安二十四计", "Doctor X"] { #expect(!DanmakuNames.isGeneric(title), "\(title)") }
}

@Test func danmakuQueryKeepsWhatReadsTheSameAndUsesTheTMDBMatch() {
    func context(_ video: String, _ episode: String) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com")!, sourceKey: "s", sourceName: "S", videoID: "v",
                               videoName: video, episodeID: "e", episodeName: episode, episodeFlag: "f")
    }
    // The same work as written stays as written: its cache and a hand pick still find it.
    let same = context("绝命毒师第五季", "1")
    #expect(DanmakuQuery(same).context(same).videoName == "绝命毒师第五季")
    #expect(DanmakuQuery(same).context(same).episodeName == "第1集")
    let season = context("庆余年", "第2季-01-4K")
    #expect(DanmakuQuery(season).context(season).videoName == "庆余年 第二季")
    // TMDB: the work's own title and season, a film's year.
    let sequel = context("喜人奇妙夜2", "第5期上")
    #expect(DanmakuQuery(sequel, hint: .init(title: "喜人奇妙夜", isMovie: false, season: 2, year: "2024")).context(sequel).videoName == "喜人奇妙夜 第二季")
    #expect(DanmakuQuery(sequel, hint: .init(title: "喜人奇妙夜", isMovie: false, season: 2, year: "2024")).year == nil)
    let film = context("沙丘2", "HD中字")
    let query = DanmakuQuery(film, hint: .init(title: "沙丘2", isMovie: true, season: nil, year: "2024"))
    #expect(query.isMovie && query.year == "2024" && query.context(film).episodeName == "正片")
    // An episode named nothing surer keeps its name; a file keeps its own name for a server's match.
    let odd = context("测试剧", "番外：后来")
    #expect(DanmakuQuery(odd).context(odd).episodeName == "番外：后来")
    let file = context("长安二十四计", "[6.5GB]The.Vendetta.of.An.2025.S01E17.2160p.mp4【C 长安】")
    #expect(DanmakuQuery(file).fileName == "The.Vendetta.of.An.2025.S01E17.2160p.mp4")
}
