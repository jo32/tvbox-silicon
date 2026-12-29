import Foundation
import Testing
@testable import TVCore

@Test func onlyABilibiliVideosPageTakesComments() {
    #expect(BilibiliDanmakuTarget(page: URL(string: "https://www.bilibili.com/bangumi/play/ep779775")!, offset: 0) != nil)
    #expect(BilibiliDanmakuTarget(page: URL(string: "https://www.bilibili.com/video/BV1xx411c7mD?p=1")!, offset: 0) != nil)
    for other in ["https://www.bilibili.com/read/cv1", "https://www.iqiyi.com/v_pmh8cpkrtg.html", "https://example.com/video/BV1xx411c7mD"] {
        #expect(BilibiliDanmakuTarget(page: URL(string: other)!, offset: 0) == nil)
    }
}

@Test func aCommentGoesToTheEpisodeOnThePage() async throws {
    let season = #"{"code":0,"result":{"episodes":[{"id":1,"aid":10,"cid":100},{"id":2,"aid":20,"cid":200}]}}"#
    let view = #"{"code":0,"data":{"aid":30,"cid":300}}"#
    let http = DanmakuHTTP { Data(($0.url!.path.contains("season") ? season : view).utf8) }
    let episode = try #require(BilibiliDanmakuTarget(page: URL(string: "https://www.bilibili.com/bangumi/play/ep2")!, offset: 0))
    #expect(try #require(try await episode.video(http: http)) == (20, 200))
    let video = try #require(BilibiliDanmakuTarget(page: URL(string: "https://www.bilibili.com/video/BV1xx411c7mD")!, offset: 0))
    #expect(try #require(try await video.video(http: http)) == (30, 300))
    // An episode the list doesn't have is no one else's.
    let gone = try #require(BilibiliDanmakuTarget(page: URL(string: "https://www.bilibili.com/bangumi/play/ep3")!, offset: 0))
    #expect(try await gone.video(http: http) == nil)
}

@Test func aCommentIsPostedAtTheFeedsOwnTime() {
    let page = URL(string: "https://www.bilibili.com/bangumi/play/ep2")!
    // Comments moved 5 s later: what is on screen at 65 s is the feed's 60 s.
    let fields = BilibiliDanmakuTarget.page(page, offset: 5).fields("好", at: 65, color: 0xFE0302, aid: 20, cid: 200)
    #expect(fields["progress"] == "60000")
    #expect(fields["oid"] == "200" && fields["aid"] == "20" && fields["avid"] == nil && fields["msg"] == "好" && fields["color"] == String(0xFE0302))
    #expect(BilibiliDanmakuTarget.page(page, offset: 5).fields("好", at: 2, color: 0, aid: 1, cid: 1)["progress"] == "0")
    #expect(BilibiliDanmakuTarget.part(aid: 1, cid: 2).fields("好", at: 65.5, color: 0, aid: 1, cid: 2)["progress"] == "65500")
}

/// Results kept by an earlier version have no page.
@Test func danmakuKeptBeforeStillReads() throws {
    let kept = #"{"comments":[],"track":"t","source":"s","cached":false,"state":"loaded"}"#
    #expect(try JSONDecoder().decode(AutomaticDanmakuResult.self, from: Data(kept.utf8)).page == nil)
}
