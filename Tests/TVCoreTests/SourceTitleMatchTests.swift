import Foundation
import Testing
@testable import TVCore

private func site(_ key: String) -> Site { Site(key: key, name: key, type: 3, api: "csp_\(key)", raw: [:]) }
private func video(_ name: String, year: String? = nil, id: String? = nil) -> Video { Video(id: id ?? name, name: name, year: year) }

@Test func sourceTitleMatchKeepsOnlyTheWork() {
    let wanted = SourceTitleMatch.Wanted(names: ["绝命毒师", "Breaking Bad"], year: 2008)
    let videos = [video("絕命毒師"), video("绝命毒师 第二季"), video("绝命毒师电影版"), video("BREAKING BAD 【4K】"),
                  video("毒师"), Video(id: "f", name: "绝命毒师", category: "folder"), Video(id: "a", name: "绝命毒师", action: "LoginShow")]
    let found = SourceTitleMatch.candidates(videos, site: site("s"), wanted: wanted)
    #expect(found.map(\.video.name) == ["絕命毒師", "绝命毒师 第二季", "BREAKING BAD 【4K】"])
    #expect(found.map(\.laterSeason) == [nil, 2, nil])
}

@Test func sourceTitleMatchWidensToTMDBsOtherNames() {
    // TMDB lists the work as 龙珠超; the sources list it as 七龙珠超 (#2608).
    let wanted = SourceTitleMatch.Wanted(names: ["龙珠超", "Dragon Ball Super"], year: 2015)
    let videos = [video("七龙珠超", year: "2015")]
    #expect(SourceTitleMatch.candidates(videos, site: site("s"), wanted: wanted).isEmpty)
    let widened = wanted.widened(with: ["七龙珠超"])
    #expect(widened != nil)
    #expect(SourceTitleMatch.candidates(videos, site: site("s"), wanted: widened!).map(\.video.name) == ["七龙珠超"])
    #expect(wanted.widened(with: ["龙珠超"]) == nil)
}

/// The Worker's other names reach the app: a `let` with a default value was skipped by the decoder (#2608).
@Test func tmdbDetailsDecodeTheirOtherNames() throws {
    var json: [String: Any] = [
        "mediaType": "tv", "id": 1, "name": "龙珠超", "originalName": "Dragon Ball Super", "tagline": "", "overview": "",
        "genres": [String](), "voteCount": 0, "countries": [String](), "cast": [Any](), "crew": [Any](), "networks": [String](), "seasons": [Any](),
        "link": "https://www.themoviedb.org/tv/1",
    ]
    let saved = try JSONDecoder().decode(TMDBMatch.Details.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(saved.otherNames == nil)
    json["otherNames"] = ["七龙珠超"]
    let details = try JSONDecoder().decode(TMDBMatch.Details.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(details.otherNames == ["七龙珠超"])
}

/// A series' sources may number its later seasons with a bare number (种地吧 3): those are its seasons, never a film's
/// sequels (#7865).
@Test func sourceTitleMatchReadsABareSeasonNumberForASeries() {
    let videos = [video("种地吧"), video("种地吧 2"), video("种地吧3【4K】"), video("种地吧 2023"), video("种地吧少年篇 4")]
    let series = SourceTitleMatch.Wanted(names: ["种地吧"], year: 2023, numberedSeasons: true)
    let found = SourceTitleMatch.candidates(videos, site: site("s"), wanted: series)
    #expect(found.map(\.video.name) == ["种地吧", "种地吧 2", "种地吧3【4K】"])
    #expect(found.map(\.laterSeason) == [nil, 2, 3])
    let film = SourceTitleMatch.Wanted(names: ["复仇者联盟"], year: 2012)
    #expect(SourceTitleMatch.candidates([video("复仇者联盟"), video("复仇者联盟2")], site: site("s"), wanted: film).map(\.video.name) == ["复仇者联盟"])
    #expect(SourceTitleMatch.numberedSeason("种地吧 3")?.core == "种地吧")
    #expect(SourceTitleMatch.numberedSeason("种地吧 3")?.season == 3)
    #expect(SourceTitleMatch.numberedSeason("种地吧 1") == nil)
    #expect(SourceTitleMatch.numberedSeason("种地吧 2023") == nil)
}

@Test func sourceTitleMatchTreatsAFirstSeasonAsTheWork() {
    let wanted = SourceTitleMatch.Wanted(names: ["庆余年"], year: 2019)
    let found = SourceTitleMatch.candidates([video("庆余年 第一季", year: "2019")], site: site("s"), wanted: wanted)
    #expect(found.first?.laterSeason == nil)
    #expect(found.first?.decisive == true)
}

@Test func sourceTitleMatchReadsTheYear() {
    #expect(SourceTitleMatch.fit("2008", 2008) == .same)
    #expect(SourceTitleMatch.fit("2009-01-20", 2008) == .same)
    #expect(SourceTitleMatch.fit("2012年", 2008) == .other)
    #expect(SourceTitleMatch.fit("", 2008) == .unknown)
    #expect(SourceTitleMatch.fit("未知", 2008) == .unknown)
    #expect(SourceTitleMatch.fit("2008", nil) == .unknown)
}

@Test func sourceTitleMatchRanksYearThenSourceOrder() {
    let wanted = SourceTitleMatch.Wanted(names: ["流浪地球"], year: 2019)
    let first = site("first"), second = site("second"), third = site("third"), unlisted = site("unlisted")
    let all = SourceTitleMatch.candidates([video("流浪地球", year: "1999")], site: first, wanted: wanted)
        + SourceTitleMatch.candidates([video("流浪地球")], site: second, wanted: wanted)
        + SourceTitleMatch.candidates([video("流浪地球 第二部", year: "2023"), video("流浪地球", year: "2019", id: "x")], site: third, wanted: wanted)
        + SourceTitleMatch.candidates([video("流浪地球", year: "2019")], site: unlisted, wanted: wanted)
    let ranked = SourceTitleMatch.ranked(all, sourceOrder: ["first": 0, "second": 1, "third": 2])
    // The right year first (the listed source before the unlisted one), then no year, then another year, then the
    // later season.
    #expect(ranked.map(\.site.key) == ["third", "unlisted", "second", "first", "third"])
    #expect(ranked.first?.video.id == "x")
    #expect(ranked.last?.laterSeason == 2)
}

@Test func sourceTitleMatchWithoutAYearKeepsTheSourceOrder() {
    let wanted = SourceTitleMatch.Wanted(names: ["Severance"], year: nil)
    let all = SourceTitleMatch.candidates([video("Severance")], site: site("b"), wanted: wanted)
        + SourceTitleMatch.candidates([video("severance")], site: site("a"), wanted: wanted)
    let ranked = SourceTitleMatch.ranked(all, sourceOrder: ["a": 0, "b": 1])
    #expect(ranked.map(\.site.key) == ["a", "b"])
    #expect(ranked.allSatisfy { !$0.decisive })
}

/// Picking a season and picking a source coexist (#10089): an Emby series is one candidate holding every season,
/// so season three from it is not replaced by another source's season-three title once the viewer chose Emby,
/// and that source's own season-three title wins over another source's either way.
@Test func sourceTitleMatchPickKeepsTheViewersSourceAcrossSeasons() {
    let wanted = SourceTitleMatch.Wanted(names: ["庆余年"], year: 2019, numberedSeasons: true)
    let emby = Site(key: "builtin.files.alist.1", name: "我的emby", type: 3, api: "csp_YingxiaCloudFiles",
                    raw: ["cloudFilesMediaServerKind": .string("emby")])
    let cat = site("cat")
    let matches = SourceTitleMatch.candidates([video("庆余年")], site: emby, wanted: wanted)
        + SourceTitleMatch.candidates([video("庆余年"), video("庆余年 第三季")], site: cat, wanted: wanted)
    let chosen = matches[0]
    #expect(SourceTitleMatch.isWholeSeries(chosen))
    #expect(SourceTitleMatch.pick(matches: matches, chosen: chosen, season: 3, finished: true,
                                  pickedByViewer: true)?.site.key == emby.key)
    // Settled on by the page, not picked: another source's third season stands in, as before.
    #expect(SourceTitleMatch.pick(matches: matches, chosen: chosen, season: 3, finished: true,
                                  pickedByViewer: false)?.site.key == cat.key)
    // The chosen source's own third season wins over another source's.
    let own = SourceTitleMatch.candidates([video("庆余年"), video("庆余年 第三季")], site: cat, wanted: wanted)
    #expect(SourceTitleMatch.pick(matches: matches, chosen: own[0], season: 3, finished: true,
                                  pickedByViewer: false)?.video.name == "庆余年 第三季")
    #expect(SourceTitleMatch.pick(matches: matches, chosen: chosen, season: nil, finished: false,
                                  pickedByViewer: false)?.site.key == emby.key)
}

/// A film and a series of one name (#4770): the series' page ranks the series' copies first and the film's last,
/// however the sources order them, and keeps every copy for Change Source.
@Test func sourceTitleMatchSeparatesAFilmFromASeriesOfOneName() {
    let wanted = SourceTitleMatch.Wanted(names: ["傲慢与偏见"], year: 1995, numberedSeasons: true, kind: .series)
    let film = Video(id: "film", name: "傲慢与偏见", year: "2005", category: "电影,爱情")
    let series = Video(id: "series", name: "傲慢与偏见", year: "1995", category: "电视剧,爱情")
    let episodes = Video(id: "episodes", name: "傲慢与偏见", remarks: "更新至第6集")
    let unsaid = Video(id: "unsaid", name: "傲慢与偏见", year: "1995")
    let all = SourceTitleMatch.candidates([film], site: site("first"), wanted: wanted)
        + SourceTitleMatch.candidates([unsaid, episodes, series], site: site("second"), wanted: wanted)
    let ranked = SourceTitleMatch.ranked(all, sourceOrder: ["first": 0, "second": 1])
    #expect(ranked.map(\.video.id) == ["series", "episodes", "unsaid", "film"])
    #expect(ranked.map(\.kind) == [.same, .same, .unknown, .other])
    // The film in the series' own year still doesn't settle the page at once.
    let sameYearFilm = SourceTitleMatch.candidates(
        [Video(id: "f", name: "傲慢与偏见", year: "1995", category: "电影")], site: site("s"), wanted: wanted)
    #expect(sameYearFilm.first?.decisive == false)
    #expect(ranked[2].decisive == true)
}

/// The film's page likewise: a series copy (its category, or a season in its name) ranks below one that says
/// neither, and an anime category says neither, a film and a series both being anime.
@Test func sourceTitleMatchSeparatesASeriesFromAFilmOfOneName() {
    let wanted = SourceTitleMatch.Wanted(names: ["傲慢与偏见"], year: 2005, kind: .movie)
    let videos = [Video(id: "series", name: "傲慢与偏见", year: "2005", category: "电视剧"),
                  Video(id: "season", name: "傲慢与偏见 第一季", year: "2005"),
                  Video(id: "anime", name: "傲慢与偏见", year: "2005", category: "动画"),
                  Video(id: "film", name: "傲慢与偏见", year: "2005", category: "电影")]
    let ranked = SourceTitleMatch.ranked(SourceTitleMatch.candidates(videos, site: site("s"), wanted: wanted),
                                         sourceOrder: ["s": 0])
    #expect(ranked.map(\.video.id) == ["film", "anime", "series", "season"])
    #expect(ranked.map(\.kind) == [.same, .unknown, .other, .other])
}

@Test func sourceTitleMatchReadsTheKind() {
    #expect(SourceTitleMatch.kindFit(Video(id: "a", name: "x", category: "综艺"), wanted: .series) == .same)
    #expect(SourceTitleMatch.kindFit(Video(id: "b", name: "x", category: "纪录片"), wanted: .movie) == .unknown)
    #expect(SourceTitleMatch.kindFit(Video(id: "c", name: "x", remarks: "HD"), wanted: .movie) == .unknown)
    #expect(SourceTitleMatch.kindFit(Video(id: "d", name: "x", category: "电影"), wanted: nil) == .unknown)
    // A film named for the seasons, or listed as one episode in all, is not taken for a series.
    #expect(SourceTitleMatch.kindFit(Video(id: "e", name: "四季"), wanted: .movie) == .unknown)
    #expect(SourceTitleMatch.kindFit(Video(id: "g", name: "x", remarks: "全1集"), wanted: .movie) == .unknown)
    #expect(SourceTitleMatch.kindFit(Video(id: "h", name: "x", remarks: "全24集"), wanted: .movie) == .other)
    // Widening to TMDB's other names keeps the kind.
    let wanted = SourceTitleMatch.Wanted(names: ["傲慢与偏见"], year: 1995, kind: .series)
    let widened = wanted.widened(with: ["Pride and Prejudice"])
    let found = SourceTitleMatch.candidates(
        [Video(id: "f", name: "Pride and Prejudice", category: "电影")], site: site("s"), wanted: widened!)
    #expect(found.first?.kind == .other)
}

/// With the viewer's own order on, a source that gives no year or kind keeps its place (#10777).
@Test func sourceTitleMatchFollowsTheViewersOwnOrder() {
    let wanted = SourceTitleMatch.Wanted(names: ["傲慢与偏见"], year: 1995, kind: .series)
    func found(_ key: String, _ videos: Video...) -> [SourceTitleMatch.Candidate] {
        SourceTitleMatch.candidates(videos, site: site(key), wanted: wanted)
    }
    let all = found("other", Video(id: "other", name: "傲慢与偏见", year: "1995", category: "电影"))
        + found("old", Video(id: "old", name: "傲慢与偏见", year: "2005", category: "电视剧"))
        + found("top", Video(id: "top", name: "傲慢与偏见"))
        + found("second", Video(id: "bare", name: "傲慢与偏见"), Video(id: "full", name: "傲慢与偏见", year: "1995", category: "电视剧"))
    let order = ["other": 0, "old": 1, "top": 2, "second": 3]
    let ranked = SourceTitleMatch.ranked(all, sourceOrder: order, followsOwnOrder: true)
    #expect(ranked.map(\.video.id) == ["top", "full", "bare", "old", "other"])
    #expect(SourceTitleMatch.ranked(all, sourceOrder: order).first?.video.id == "full")
}
