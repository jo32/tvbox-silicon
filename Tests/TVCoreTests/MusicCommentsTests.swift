import XCTest
@testable import TVCore

final class MusicCommentsTests: XCTestCase {
    func testQQParseHotFirstDeduped() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"code":0,
         "hot_comment":{"commentlist":[{"commentid":"a","nick":"Ann","rootcommentcontent":"hot one","praisenum":42,"time":1700000000,"avatarurl":"http://y.gtimg.cn/a.jpg"}],"commenttotal":1},
         "comment":{"commentlist":[
           {"commentid":"a","nick":"Ann","rootcommentcontent":"hot one","praisenum":42,"time":1700000000},
           {"commentid":"b","nick":"Bob","rootcommentcontent":"new one","praisenum":0,"time":1700001000}],"commenttotal":2}}
        """#.utf8))
        let rows = MusicComments.parseQQ(json, page: 0)
        XCTAssertEqual(rows.map(\.id), ["qq:a", "qq:b"])
        XCTAssertTrue(rows[0].hot)
        XCTAssertEqual(rows[0].likes, 42)
        XCTAssertEqual(rows[0].avatar?.scheme, "https")
        XCTAssertFalse(rows[1].hot)
    }

    func testNetEaseParseHotFirstDeduped() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"code":200,"total":2,
         "hotComments":[{"commentId":1,"content":"hot one","likedCount":823334,"time":1413530574252,"user":{"nickname":"Ann","avatarUrl":"http://p3.music.126.net/a.jpg"}}],
         "comments":[
           {"commentId":1,"content":"hot one","likedCount":823334,"time":1413530574252,"user":{"nickname":"Ann"}},
           {"commentId":2,"content":"new one","likedCount":3,"time":1700001000000,"user":{"nickname":"Bob"}}]}
        """#.utf8))
        let rows = MusicComments.parseNetEase(json, page: 0)
        XCTAssertEqual(rows.map(\.id), ["netease:1", "netease:2"])
        XCTAssertTrue(rows[0].hot)
        XCTAssertEqual(rows[0].likes, 823334)
        XCTAssertEqual(rows[0].date?.timeIntervalSince1970 ?? 0, 1413530574.252, accuracy: 0.001)
    }

    func testPlatformsNeedCatalogIDs() {
        var track = MusicTrack(platform: .netease, songID: "186016", title: "T", artists: ["A"])
        XCTAssertEqual(MusicComments.platforms(for: track), [.netease])
        track.qqSongID = "97773"
        XCTAssertEqual(MusicComments.platforms(for: track), [.qq, .netease])
        let local = MusicTrack(platform: .local, songID: "x", title: "T", artists: ["A"])
        XCTAssertEqual(MusicComments.platforms(for: local), [])
    }
}
