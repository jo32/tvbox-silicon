import Foundation
import Testing
@testable import TVCore

private struct Hit { let id: String; let name: String; var year: String? = nil; var note = ""; var folder = false; var rank = 0 }

private func groups(_ hits: [Hit]) -> [SearchTitleGroups.Group<Hit>] {
    SearchTitleGroups.group(hits, id: \.id, name: \.name, year: \.year, note: \.note, mergeable: { !$0.folder }, sourceRank: \.rank)
}

@Test func copiesOfOneWorkMakeOneGroup() {
    let result = groups([
        Hit(id: "a", name: "凡人修仙传"),
        Hit(id: "b", name: "凡人修仙傳【4K高码】"),
        Hit(id: "c", name: "凡人 修仙传 [国语]"),
        Hit(id: "d", name: "凡人修仙传 第二季"),
        Hit(id: "e", name: "完全不同"),
    ])
    #expect(result.map { $0.items.map(\.id) } == [["b", "a", "c"], ["d"], ["e"]])
}

@Test func theFirstSeasonIsTheWorkItself() {
    #expect(groups([Hit(id: "a", name: "庆余年"), Hit(id: "b", name: "庆余年 第一季")]).count == 1)
}

@Test func differentYearsAreDifferentWorks() {
    let result = groups([
        Hit(id: "old", name: "射雕英雄传", year: "1983"),
        Hit(id: "new", name: "射雕英雄传", year: "2017"),
        Hit(id: "near", name: "射雕英雄传", year: "2018-01-02"),
        Hit(id: "none", name: "射雕英雄传"),
    ])
    #expect(result.map { $0.items.map(\.id) } == [["old", "none"], ["new", "near"]])
    #expect(Set(result.map(\.id)).count == 2)
}

@Test func aYearlessCopyJoinsTheFirstGroupAndLetsItTakeAYear() {
    let result = groups([Hit(id: "a", name: "X"), Hit(id: "b", name: "X", year: "2020"), Hit(id: "c", name: "X", year: "2001")])
    #expect(result.map { $0.items.map(\.id) } == [["a", "b"], ["c"]])
}

@Test func settingsStayAlone() {
    let result = groups([Hit(id: "a", name: "凡人修仙传", folder: true), Hit(id: "b", name: "凡人修仙传")])
    #expect(result.count == 2)
    #expect(result[0].id == "item:a")
}

/// What one search for 龙餐馆 returned (11-30, a user's phone): cloud-drive and forum copies name the year and pile
/// notes after it.
@Test func yearsAndNotesInTheNameStillMakeOneWork() {
    let names = ["欢迎来龙餐馆", "欢迎来龙餐馆（臻彩）", "【电影】欢迎来龙餐馆.2026", "欢迎来龙餐馆（2026）+高清版",
                 "欢迎来龙餐馆 (2026)【电影】沈腾&蒋奇明【4K杜比视界60帧】文牧野导演【"]
    let result = groups(names.enumerated().map { Hit(id: "\($0.offset)", name: $0.element) }
                        + [Hit(id: "bts", name: "《欢迎来龙餐馆》优酷独家幕后记录")])
    #expect(result.count == 2)
    #expect(result[0].items.count == 5)
}

@Test func aYearThatIsTheNameOrASeasonAfterTheYearStaysPut() {
    #expect(SearchTitleGroups.workKey("2046") == SearchTitleGroups.workKey("2046 4K"))
    #expect(SearchTitleGroups.workKey("一人之下 (2024) 第二季") != SearchTitleGroups.workKey("一人之下"))
    #expect(SearchTitleGroups.titleYear("欢迎来龙餐馆.2026") == 2026)
    #expect(SearchTitleGroups.titleYear("2046") == nil)
}

@Test func theSharperCopyThenTheHealthierSourceLeads() {
    let result = groups([
        Hit(id: "sd", name: "X"),
        Hit(id: "slow4k", name: "X", note: "4K", rank: 1),
        Hit(id: "fast4k", name: "X", note: "4K"),
        Hit(id: "hd", name: "X 1080P"),
    ])
    #expect(result[0].items.map(\.id) == ["fast4k", "slow4k", "hd", "sd"])
}

@Test func groupIDsStayPutAsMoreCopiesArrive() {
    let first = groups([Hit(id: "a", name: "X", year: "2020")])
    let later = groups([Hit(id: "a", name: "X", year: "2020"), Hit(id: "b", name: "X 4K", year: "2020")])
    #expect(first[0].id == later[0].id)
    #expect(later[0].best.id == "b")
}

@Test func qualityHintsReadCommonTags() {
    #expect(VideoQualityHint.label("凡人修仙传【4K高码】") == "4K")
    #expect(VideoQualityHint.label("X 2160p HDR10") == "4K HDR")
    #expect(VideoQualityHint.label("蓝光") == "1080P")
    #expect(VideoQualityHint.label("更新至20集") == nil)
    #expect(VideoQualityHint.label("第1080集") == "1080P")  // only a hint
    #expect(VideoQualityHint.label("Mask4K") == nil)
    #expect(VideoQualityHint.rank("杜比视界 4K") > VideoQualityHint.rank("4K"))
    #expect(VideoQualityHint.rank("720P") < VideoQualityHint.rank("1080P"))
}

@Test func qualityTiersFollowTheSortOrder() {
    // 4K/2160P/UHD/HDR/DV > 1080P/蓝光/BD > 720P > the rest (#2841, #2181).
    for text in ["X 4K", "X.2160p.WEB-DL", "X UHD", "X HDR", "X 1080P HDR10", "X DV", "杜比视界"] {
        #expect(VideoQualityHint.tier(text) == 3, "\(text)")
    }
    for text in ["X 1080P", "X 蓝光", "X BD中字", "X.BluRay.x264", "X [BDRip]"] {
        #expect(VideoQualityHint.tier(text) == 2, "\(text)")
    }
    #expect(VideoQualityHint.tier("X 720P") == 1)
    for text in ["X", "更新至20集", "X 480P", "DVD", "Mask4K", "BDSM"] {
        #expect(VideoQualityHint.tier(text) == 0, "\(text)")
    }
}

@Test func qualitySortIsStableAndPrefersTheResultsOwnWords() {
    struct R { let name: String; let source: String }
    let items = [R(name: "A", source: "S"), R(name: "B 720P", source: "S"), R(name: "C", source: "玩偶|4K"),
                 R(name: "D 1080P", source: "S"), R(name: "E 4K", source: "S"), R(name: "F", source: "S"),
                 R(name: "G 1080P", source: "S")]
    let sorted = VideoQualityHint.sorted(items, titles: { [$0.name] }, sources: { [$0.source] }).map(\.name)
    // E says 4K itself, so it leads C, whose source only claims it; ties keep the order they came in.
    #expect(sorted == ["E 4K", "C", "D 1080P", "G 1080P", "B 720P", "A", "F"])
}

@Test func aiRankingReadsTheReplyAndKeepsWhatItLeftOut() throws {
    let ids = ["1", "2", "3", "4"]
    let reply = "Sure!\n```json\n{\"order\": [\"3\", 1, \"3\", \"9\"], \"unrelated\": [\"4\", \"8\"]}\n```"
    let ranking = try #require(SearchAIRanking.parse(reply, ids: ids))
    #expect(ranking.order == ["3", "1", "2", "4"])
    #expect(ranking.unrelated == ["4"])
    #expect(SearchAIRanking.parse("no json here", ids: ids) == nil)
    #expect(SearchAIRanking.parse("{\"order\": [], \"unrelated\": [\"1\",\"2\",\"3\",\"4\"]}", ids: ids) == nil)
}

@Test func aiRankingPromptCarriesNoAddresses() {
    let prompt = SearchAIRanking.prompt(keyword: "凡人", entries: [.init(id: "1", title: "凡人修仙传", year: "2020", note: "更新至20集", sources: 3, quality: "4K")])
    #expect(prompt.hasPrefix("Search: 凡人\n"))
    #expect(prompt.contains("\"sources\":3"))
    #expect(!prompt.contains("http"))
}

private struct ScriptedClient: AgentModelClient {
    let reply: String
    func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec]) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text(reply)); continuation.yield(.finished(inputTokens: nil, outputTokens: nil)); continuation.finish()
        }
    }
    func models() async throws -> [AgentModelInfo] { [] }
}

@Test func aiRankingMapsNumbersBackToTheEntriesIDs() async throws {
    let entries = [SearchAIRanking.Entry(id: "work:a#", title: "A"), .init(id: "work:b#", title: "B"), .init(id: "work:c#", title: "C")]
    let ranking = try await SearchAIRanking.rank(keyword: "b", entries: entries,
                                                  client: ScriptedClient(reply: "{\"order\":[\"2\",\"1\"],\"unrelated\":[\"3\"]}"), model: "m")
    #expect(ranking.order == ["work:b#", "work:a#", "work:c#"])
    #expect(ranking.unrelated == ["work:c#"])
}

@Test func withTheSamePictureMoreEpisodesLead() {
    let result = groups([Hit(id: "155", name: "X", note: "更新至155集"), Hit(id: "160", name: "X", note: "更新至160集"), Hit(id: "none", name: "X")])
    #expect(result[0].items.map(\.id) == ["160", "155", "none"])
    #expect(SearchTitleGroups.episodes("全 40 集") == 40)
    #expect(SearchTitleGroups.episodes("HD") == 0)
}

/// A streaming search groups its growing results again for every batch of answers; with a memo each title is read
/// once, and the groups come out exactly as they do without one (#3993).
@Test func aMemoGroupsGrowingResultsAsWithoutOne() {
    let first = [
        Hit(id: "a", name: "凡人修仙传", note: "更新至192集"),
        Hit(id: "b", name: "凡人修仙傳【4K高码】", rank: 1),
        Hit(id: "c", name: "凡人修仙传 第二季"),
        Hit(id: "d", name: "射雕英雄传 (2017)"),
        Hit(id: "e", name: "设置", folder: true),
    ]
    let more = first + [
        Hit(id: "f", name: "凡人修仙传", note: "HD"),
        Hit(id: "g", name: "射雕英雄传", year: "1983"),
        Hit(id: "h", name: "射雕英雄传 (2017)", note: "全集", rank: 2),
    ]
    let memo = SearchTitleGroups.Memo()
    func remembered(_ hits: [Hit]) -> [SearchTitleGroups.Group<Hit>] {
        SearchTitleGroups.group(hits, id: \.id, name: \.name, year: \.year, note: \.note, mergeable: { !$0.folder },
                                sourceRank: \.rank, memo: memo)
    }
    for hits in [first, more, more] {
        let plain = groups(hits), kept = remembered(hits)
        #expect(kept.map(\.id) == plain.map(\.id))
        #expect(kept.map { $0.items.map(\.id) } == plain.map { $0.items.map(\.id) })
    }
}

@Test func aMemoSplitsAsWithoutOneAndStartsOverForANewKeyword() {
    let titles = ["凡人修仙传", "凡人修仙傳 4K", "仙剑奇侠传", "修仙", "凡人的生活"]
    let memo = TitleMatch.Memo()
    for keyword in ["凡人修仙传", "凡人修仙传", "仙剑", ""] {
        let plain = TitleMatch.split(titles, keyword: keyword, title: { $0 })
        let kept = TitleMatch.split(titles, keyword: keyword, title: { $0 }, memo: memo)
        #expect(kept.matching == plain.matching && kept.other == plain.other)
    }
}

@Test func exactTitlesAreTheWorkItself() {
    #expect(SearchTitleGroups.isExact(title: "凡人修仙传", keyword: "凡人修仙传"))
    // Bracketed notes, quality/language tags, a set-off year and script/punctuation differences still count.
    #expect(SearchTitleGroups.isExact(title: "凡人修仙傳【4K高码】", keyword: "凡人修仙传"))
    #expect(SearchTitleGroups.isExact(title: "凡人 修仙传 [国语]", keyword: "凡人修仙传"))
    #expect(SearchTitleGroups.isExact(title: "欢迎来龙餐馆（2026）+高清版", keyword: "欢迎来龙餐馆"))
    #expect(SearchTitleGroups.isExact(title: "Mission: Impossible", keyword: "mission impossible"))
    // A season past the first, on either side, is still the work that was searched for.
    #expect(SearchTitleGroups.isExact(title: "凡人修仙传 第二季", keyword: "凡人修仙传"))
    #expect(SearchTitleGroups.isExact(title: "凡人修仙传", keyword: "凡人修仙传第二季"))
    // A bare season number is a season too (#6510).
    #expect(SearchTitleGroups.isExact(title: "喜人奇妙夜第三季", keyword: "喜人奇妙夜3"))
    #expect(SearchTitleGroups.isExact(title: "喜人奇妙夜3", keyword: "喜人奇妙夜"))
    // A code naming the work, with the words after it set aside (#6693); case and the hyphen never mattered.
    #expect(SearchTitleGroups.isExact(title: "SIVR-059 【VR】标题", keyword: "sivr-059"))
    #expect(SearchTitleGroups.isExact(title: "SIVR059 标题", keyword: "sivr-059"))
    #expect(SearchTitleGroups.isExact(title: "【VR】SIVR-059 标题", keyword: "SIVR059"))
}

@Test func looselyRelatedTitlesAreNotExact() {
    #expect(!SearchTitleGroups.isExact(title: "凡人修仙传之仙界篇", keyword: "凡人修仙传"))
    #expect(!SearchTitleGroups.isExact(title: "凡人", keyword: "凡人修仙传"))
    // An alias or another language's name is not exact, however right the copy is.
    #expect(!SearchTitleGroups.isExact(title: "Avengers: Endgame", keyword: "复仇者联盟4"))
    #expect(!SearchTitleGroups.isExact(title: "完全不同", keyword: "凡人修仙传"))
    #expect(!SearchTitleGroups.isExact(title: "凡人修仙传", keyword: ""))
    // A different code is a different work, and a non-code keyword gains nothing from the code rule (#6693).
    #expect(!SearchTitleGroups.isExact(title: "SIVR-0599 【VR】标题", keyword: "sivr-059"))
    #expect(!SearchTitleGroups.isExact(title: "SIVR-06 【VR】标题", keyword: "sivr-059"))
    #expect(!SearchTitleGroups.isExact(title: "Frozen 2", keyword: "frozen"))
}

/// #9316: trailers, clips and interviews are told from works whose names hold the same words.
@Test func extrasAreToldFromTheWork() {
    for title in ["流浪地球 幕后花絮", "【预告】流浪地球2", "流浪地球2先导预告片", "流浪地球花絮合集", "预告片合集", "吴京独家专访", "流浪地球 制作特辑", "Dune - Official Trailer 2", "Dune (Behind the Scenes)"] {
        #expect(SearchTitleGroups.isExtra(title: title, keyword: "流浪地球"), "\(title)")
    }
    for title in ["流浪地球", "预告犯", "采访杀手的人", "幕后玩家", "Trailer Park Boys", "春节特辑"] {
        #expect(!SearchTitleGroups.isExtra(title: title, keyword: "流浪地球"), "\(title)")
    }
    // Asked for, they are the results.
    #expect(!SearchTitleGroups.isExtra(title: "流浪地球 花絮", keyword: "流浪地球 花絮"))
}
