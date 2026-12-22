import Foundation
import Testing
@testable import TVCore

@Test func catalogAutomaticDanmakuRequiresOneUnambiguousTitleAndSeason() {
    let original = CatalogDanmakuAnime(id: "1", title: "葬送的芙莉莲", type: "TV")
    let otherSeason = CatalogDanmakuAnime(id: "2", title: "葬送的芙莉莲 第2季", type: "TV")
    #expect(CatalogDanmakuMatcher.anime(title: " 葬送的芙莉莲 ", in: [otherSeason, original])?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "不存在", in: [original]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉莲", in: [original, CatalogDanmakuAnime(id: "3", title: original.title, type: "Movie")]) == nil)
}

@Test func catalogAutomaticDanmakuUsesHighConfidenceTitleSimilarityAsFallback() {
    let match = CatalogDanmakuAnime(id: "1", title: "葬送的芙莉莲", year: "2023")
    let unrelated = CatalogDanmakuAnime(id: "2", title: "海贼王", year: "1999")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连", year: "2023", in: [unrelated, match])?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连", in: [unrelated, match])?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送芙莉莲", year: "2023", in: [match])?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连", year: "2022", in: [match]) == nil)
    // A named season stays significant even when the unseasoned title is otherwise very close.
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连第二季", in: [match]) == nil)
}

@Test func catalogAutomaticDanmakuTreatsFirstSeasonAsUnseasoned() {
    let unseasoned = CatalogDanmakuAnime(id: "1", title: "长安的荔枝", year: "2025")
    let first = CatalogDanmakuAnime(id: "2", title: "长安的荔枝第一季", year: "2025")
    let second = CatalogDanmakuAnime(id: "3", title: "长安的荔枝第二季", year: "2025")
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝第一季", year: "2025", in: [unseasoned])?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝", year: "2025", in: [first])?.id == "2")
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝第一季", year: "2025", in: [second]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝第二季", year: "2025", in: [unseasoned, first]) == nil)
}

@Test func catalogAutomaticDanmakuPreciseMatchingUsesStrictDice() {
    let match = CatalogDanmakuAnime(id: "1", title: "abcdefghijkl", year: "2025")
    #expect(CatalogDanmakuMatcher.anime(title: "abxdefghijkl", year: "2025", matchingMode: .smart, in: [match])?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "abxdefghijkl", year: "2025", matchingMode: .precise, in: [match]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "abcdefghijkx", year: "2025", matchingMode: .precise, in: [match])?.id == "1")
}

@Test func catalogAutomaticDanmakuIgnoresBadgeYearsAndDuplicateRows() {
    let badge = CatalogDanmakuAnime(id: "1", title: "长安的荔枝", year: "VIP")
    #expect(badge.year == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝", year: "2025", in: [badge])?.id == "1")
    let alias = CatalogDanmakuAnime(id: "2", title: "完全不同的标题啊", year: "2025")
    let exact = CatalogDanmakuAnime(id: "2", title: "长安的荔枝", year: "2025")
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝", year: "2025", in: [alias, exact])?.id == "2")
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝", year: "2025", in: [exact, exact])?.id == "2")
    let dated = CatalogDanmakuAnime(id: "2", title: "长安的荔枝", year: "2024")
    #expect(CatalogDanmakuMatcher.anime(title: "长安的荔枝", in: [exact, dated]) == nil)
}

@Test func catalogAutomaticDanmakuKeepsCloseAndDifferentYearCandidatesAmbiguous() {
    let first = CatalogDanmakuAnime(id: "1", title: "葬送的芙莉莲", year: "2023")
    let second = CatalogDanmakuAnime(id: "2", title: "葬送的芙莉链", year: "2023")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连", in: [first, second]) == nil)

    let remake = CatalogDanmakuAnime(id: "3", title: "葬送的芙莉莲", year: "2024")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连", in: [first, remake]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连", year: "2024", in: [first, remake])?.id == "3")

    let undated = CatalogDanmakuAnime(id: "4", title: "葬送的芙莉链")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉连", in: [first, undated]) == nil)

    let frozenThree = CatalogDanmakuAnime(id: "5", title: "Frozen 3")
    #expect(CatalogDanmakuMatcher.anime(title: "Frozen 2", in: [frozenThree]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "唐人街探案二", in: [.init(id: "6", title: "唐人街探案三")]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "唐人街探案II", in: [.init(id: "7", title: "唐人街探案III")]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "Rocky II", in: [.init(id: "8", title: "Rocky III")]) == nil)
}

@Test func catalogAutomaticDanmakuKeepsExactMatchesAndRejectsShortTitleGuesses() {
    let exact = CatalogDanmakuAnime(id: "1", title: "葬送的芙莉莲")
    let similar = CatalogDanmakuAnime(id: "2", title: "葬送的芙莉连")
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉莲", in: [similar, exact])?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "三休", in: [CatalogDanmakuAnime(id: "3", title: "三体")]) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "葬送的芙莉莲第二季",
        in: [CatalogDanmakuAnime(id: "4", title: "葬送的芙莉连第三季")]) == nil)
}

@Test func catalogAutomaticDanmakuRejectsTitlesBelowTheSimilarityThreshold() {
    let candidate = CatalogDanmakuAnime(id: "1", title: "abcdefghxy")
    #expect(CatalogDanmakuMatcher.anime(title: "abcdefghij", in: [candidate]) == nil)
}

@Test func catalogAutomaticDanmakuRanksEachSourceIndependently() {
    let iqiyi = CatalogDanmakuAnime(id: "1", title: "葬送的芙莉莲", source: "iqiyi", year: "2023")
    let tencent = CatalogDanmakuAnime(id: "2", title: iqiyi.title, source: "tencent", year: "2023")
    let matches = CatalogDanmakuMatcher.animeCandidates(title: "葬送的芙莉连", year: "2023", source: .automatic, in: [tencent, iqiyi])
    #expect(Set(matches.map(\.id)) == Set(["1", "2"]))
}

@Test func catalogAutomaticDanmakuRequiresAClearLeadBetweenPlausibleCandidates() {
    let query = "abcdefghijklm"
    let first = CatalogDanmakuAnime(id: "1", title: "abcdefghijkln")
    let second = CatalogDanmakuAnime(id: "2", title: "abcdefghijkno")
    #expect(CatalogDanmakuMatcher.anime(title: query, in: [first, second]) == nil)

    let nearThresholdQuery = "abcdefghijk"
    let aboveThreshold = CatalogDanmakuAnime(id: "3", title: "abcdefghiXkY")
    let justBelowThreshold = CatalogDanmakuAnime(id: "4", title: "abcdefghiXY")
    #expect(CatalogDanmakuMatcher.anime(title: nearThresholdQuery, in: [aboveThreshold, justBelowThreshold]) == nil)
}

@Test func catalogAutomaticDanmakuUnderstandsEpisodeNumbersWithoutGuessingSpecialsOrQuality() {
    for (name, expected) in [("1",1), ("第01集",1), ("第十二话",12), ("第两百零一集",201), ("EP. 02",2), ("Episode 3 - title",3)] {
        #expect(CatalogDanmakuMatcher.episodeNumber(name) == expected)
    }
    for name in ["1080P", "OVA1", "SP1", "S02E01", "正片", "0", "未知"] {
        #expect(CatalogDanmakuMatcher.episodeNumber(name) == nil)
    }
}

@Test func catalogAutomaticDanmakuReadsBareEMarkersInDriveFileNames() {
    // Drive sources pass a whole file name as the episode (#3369); a bare E/EP marker is unambiguous.
    for (name, expected) in [("E14", 14), ("EP14", 14), ("e08", 8), ("[5.1GB]E14.mkv【谷YU2026】", 14)] {
        #expect(CatalogDanmakuMatcher.episodeNumber(name) == expected)
    }
    // A season number still must not be guessed: sizes, years and S##E## stay unmatched.
    for name in ["[5.1GB]S01E08.mkv", "谷YU2026", "5.1GB", "1080P"] {
        #expect(CatalogDanmakuMatcher.episodeNumber(name) == nil)
    }
    // No marker at all: the number between the size and the extension or picture size (#8588).
    for (name, expected) in [("[1.5GB]1-4K.mp4【新LZ】", 1), ("[800MB]12.mkv", 12), ("[1.2GB] 04.mp4", 4), ("[2GB]104.1080p.mkv", 104),
                             ("[3.8GB]E01.mp3【XINLZ-2】", 1), ("第4集", 4)] {
        #expect(CatalogDanmakuMatcher.episodeNumber(name) == expected)
    }
    // Dates, picture sizes, frame rates, channels and titles are no episodes, nor is a number in another bracket's name.
    for name in ["[1.5GB]2026-01-01.mp4", "[2GB]2026.10.10-第1期.mkv", "[2.1GB]10.12第1期.mp4", "[1.2GB]10-12.mp4", "[1GB]20261204.mp4",
                 "[2GB]2160p.mp4", "[2GB]720.mp4", "[1GB]4K.mp4", "[1GB]4 K.mp4", "[1GB]60fps.mp4", "[1GB]60 fps.mp4", "[3GB]5.1声道.mkv",
                 "[3GB]5.1.mkv", "[9GB]12 Monkeys.mkv", "[字幕组] 86 不存在的战区.mp4",
                 // As before: a season is never guessed, and a bare file name gives no number.
                 "S01E04", "[1.2GB]S01E04.mp4", "04.mp4", "20261204.xxx.mp4"] {
        #expect(CatalogDanmakuMatcher.episodeNumber(name) == nil)
    }
}

@Test func catalogAutomaticDanmakuMatchesCurrentEpisodeAndKeepsMissingTracksEmpty() {
    let episodes = [CatalogDanmakuEpisode(id: "1", title: "第1话 冒险结束"), CatalogDanmakuEpisode(id: "2", title: "第2话")]
    #expect(CatalogDanmakuMatcher.episode(name: "第 2 集", in: episodes)?.id == "2")
    #expect(CatalogDanmakuMatcher.episode(name: "3", in: episodes) == nil)
    #expect(CatalogDanmakuMatcher.episode(name: "正片", in: episodes) == nil)
    #expect(CatalogDanmakuMatcher.episode(name: "正片", in: [episodes[0]])?.id == "1")
    #expect(CatalogDanmakuMatcher.episode(name: "1", in: [episodes[0], CatalogDanmakuEpisode(id: "3", title: "第1话 其他版本")]) == nil)
}

@Test func catalogDanmakuPrefersExplicitPartsOverMetadataAndPreservesAmbiguity() {
    let metadata = CatalogDanmakuEpisode(id: "fallback", title: "正片", episodeNumber: 4)
    let first = CatalogDanmakuEpisode(id: "a", title: "第4期上")
    let second = CatalogDanmakuEpisode(id: "b", title: "第4期下")
    let extra = CatalogDanmakuEpisode(id: "trailer", title: "第4期下 预告")
    let rows = [metadata, first, second, extra]
    #expect(CatalogDanmakuMatcher.episode(name: "第4期下", in: rows)?.id == "b")
    // A qualifier only breaks ties. A sole explicit episode wins regardless of its part or the metadata.
    #expect(CatalogDanmakuMatcher.episode(name: "第4期下", in: [first])?.id == "a")
    #expect(CatalogDanmakuMatcher.episode(name: "第4期上", in: [metadata, second])?.id == "b")
    #expect(CatalogDanmakuMatcher.episode(name: "第4期下", in: [second])?.id == "b")
    #expect(CatalogDanmakuMatcher.episode(name: "第4期", in: rows) == nil)
    #expect(CatalogDanmakuMatcher.episode(name: "第4期", in: [metadata, extra])?.id == "fallback")
    let cut = CatalogDanmakuEpisode(id: "cut", title: "第4期纯享版")
    #expect(CatalogDanmakuMatcher.episode(name: "第4期纯享", in: [metadata, first]) == nil)
    #expect(CatalogDanmakuMatcher.episode(name: "第4期纯享", in: [metadata, first, cut])?.id == "cut")
    #expect(CatalogDanmakuMatcher.episode(name: "第4期", in: [cut, metadata])?.id == "fallback")
    #expect(CatalogDanmakuMatcher.episode(name: "[1GB]04.strm", in: [metadata, metadata]) == nil)
    #expect(CatalogDanmakuMatcher.episodeNumber("[1GB]04.strm") == 4)
}

@Test func cancelledDanmakuImportStopsBeforeParsing() async {
    for text in [#"{"comments":[]}"#, "<i></i>"] {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try CatalogDanmakuParser.parse(Data(text.utf8))
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

@Test func catalogDanmakuRejectsMalformedRowsAndDoesNotConfuseColorWithFontSize() throws {
    let data = Data(#"""
    {"comments":[
      {"p":"2.52,5,16711680,user","m":"红色顶部"},
      {"p":"1.0,1,65280,user","m":"绿色滚动"},
      {"p":"1.0,1,65280,user","m":"绿色滚动"},
      {"p":"-1,1,0,user","m":"invalid"},
      {"p":"nan,1,0,user","m":"invalid"},
      {"p":"3,7,0,user","m":"unsupported advanced animation"},
      {"p":"3,4,255,user","m":"   "},
      {"p":"4,4,255,user","m":"蓝色底部"}]}
    """#.utf8)
    let comments = try CatalogDanmakuParser.parse(data)
    #expect(comments.count == 3)
    #expect(comments.map(\.time) == [1, 2.52, 4])
    #expect(comments.map(\.color) == [0x00ff00, 0xff0000, 0x0000ff])
    #expect(comments.map(\.mode) == [.scroll, .top, .bottom])
    #expect(throws: (any Error).self) { try CatalogDanmakuParser.parse(Data("<html>error</html>".utf8)) }
    #expect(throws: (any Error).self) { try CatalogDanmakuParser.parse(Data(repeating: 0, count: CatalogDanmakuParser.maximumBytes + 1)) }
}

/// A busy episode's file over the old 8 MB cap still loads instead of failing outright (#4209).
@Test func catalogDanmakuFileOverTheOldCapLoads() throws {
    // ~9 MB of XML comments, just over the old cap: it parses and thins to the comment limit.
    let rows = (0..<60_000).map { "<d p=\"\(Double($0) * 0.05),1,25,16777215\">\(String(repeating: "x", count: 120))</d>" }
    let data = Data(("<i>" + rows.joined() + "</i>").utf8)
    #expect(data.count > 8 * 1024 * 1024)
    let comments = try CatalogDanmakuParser.parse(data)
    #expect(comments.count <= CatalogDanmakuParser.maximumComments)
    #expect(comments.count > CatalogDanmakuParser.maximumComments - 500)
}

/// A list longer than the limit keeps comments to the end of the episode, thinning only the busy stretches (#1061).
@Test func catalogDanmakuOverTheLimitStillReachesTheEnd() throws {
    // 40,000 comments over 40 minutes in posting order, then 10 in a quiet stretch at the end.
    let busy = (0..<40_000).map { (time: Double($0) * 0.06, text: "c\($0)") }
    let quiet = (0..<10).map { (time: 3_000 + Double($0) * 4.5, text: "q\($0)") }
    let rows = busy + quiet
    let json = Data(("{\"comments\":[" + rows.map { "{\"p\":\"\($0.time),1,16777215,u\",\"m\":\"\($0.text)\"}" }.joined(separator: ",") + "]}").utf8)
    let xml = Data(("<i>" + rows.map { "<d p=\"\($0.time),1,25,16777215\">\($0.text)</d>" }.joined() + "</i>").utf8)
    for data in [json, xml] {
        let comments = try CatalogDanmakuParser.parse(data)
        #expect(comments.count <= CatalogDanmakuParser.maximumComments)
        #expect(comments.count > CatalogDanmakuParser.maximumComments - 500)
        #expect(comments.map(\.time) == comments.map(\.time).sorted())
        // Every 5-second stretch of the busy part still has comments, up to its last minute.
        let stretches = Set(comments.filter { $0.time < 2_400 }.map { Int($0.time / 5) })
        #expect(stretches.count == 480)
        // The quiet stretch keeps all of its comments.
        #expect(comments.filter { $0.text.hasPrefix("q") }.count == 10)
    }
}

@Test func catalogDanmakuAcceptsSelfHostedPrefixWithoutDuplicatingAPIVersion() throws {
    let client = try CatalogDanmakuClient(address: "https://example.com/private-prefix/api/v2/")
    #expect(client.server.absoluteString == "https://example.com/private-prefix")
    #expect(throws: (any Error).self) { try CatalogDanmakuClient(address: "https://example.com/?token=example") }
    #expect(throws: (any Error).self) { try CatalogDanmakuClient(address: "https://name:password@example.com") }
}

@Test func catalogBilibiliXMLKeepsColorAndEscapedTextAndRejectsEntityDefinitions() throws {
    let data = Data(#"<?xml version="1.0"?><i><d p="2.5,1,25,16711680,0,0,user,1">A &amp; B</d><d p="4,4,25,255,0,0,u,2">底部</d></i>"#.utf8)
    let comments = try CatalogDanmakuParser.parse(data)
    #expect(comments.count == 2)
    #expect(comments.first?.color == 0xff0000)
    #expect(comments.first?.text == "A & B")
    #expect(comments.last?.mode == .bottom)
    #expect(throws: (any Error).self) { try CatalogDanmakuParser.parse(Data("<!DOCTYPE i [<!ENTITY x 'text'>]><i/>".utf8)) }
    #expect(throws: (any Error).self) { try CatalogDanmakuParser.parse(Data("<i><d>broken".utf8)) }
}
