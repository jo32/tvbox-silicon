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

@Test func sourceTitleMatchUsesTitleAndRemarksYearWhenYearFieldIsEmpty() {
    let wanted = SourceTitleMatch.Wanted(names: ["哈利波特", "Harry Potter"], year: 2026)
    let oldInTitle = Video(id: "oldTitle", name: "哈利波特 (2001)")
    let oldInRemarks = Video(id: "oldRemarks", name: "哈利波特", remarks: "2001 / 英国")
    let newBareYear = Video(id: "newBare", name: "哈利波特 2026")
    let undated = Video(id: "undated", name: "哈利波特 [2160P]")
    let found = SourceTitleMatch.candidates([oldInTitle, oldInRemarks, undated, newBareYear], site: site("s"), wanted: wanted)
    let ranked = SourceTitleMatch.ranked(found, sourceOrder: ["s": 0])
    #expect(ranked.map(\.video.id) == ["newBare", "undated", "oldTitle", "oldRemarks"])
    #expect(ranked.map(\.year) == [.same, .unknown, .other, .other])
}
