import Foundation
import Testing
@testable import TVCore

@Test func doubanListsGiveFilmsAndSeriesWithTheirCoversAndScores() throws {
    let data = Data(#"""
    {"start":0,"count":4,"total":4,"subject_collection_items":[
      {"id":"37446297","title":"逃出布迪秀","year":"2026","type":"movie","rating":{"value":7.4,"count":28478,"max":10},
       "cover":{"url":"https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2934286660.jpg","width":1944},"card_subtitle":"2026 / 美国 / 惊悚"},
      {"id":"36675942","title":"小城良方","year":"2026","type":"tv","rating":{"value":8.0},
       "pic":{"large":"https://img2.doubanio.com/view/photo/m_ratio_poster/public/p2936709341.jpg","normal":"https://img2.doubanio.com/s.jpg"}},
      {"id":"37100984","title":"后会友期","year":"2026","type":"tv","rating":{"value":0},"pic":{"normal":"https://img3.doubanio.com/n.jpg"}},
      {"id":"1","title":"广告","type":"ad"},
      {"id":"36675942","title":"小城良方","year":"2026","type":"tv"}
    ]}
    """#.utf8)
    let items = try DoubanCatalog.parse(data)
    #expect(items.map(\.title) == ["逃出布迪秀", "小城良方", "后会友期"])
    #expect(items[0].mediaType == .movie && items[0].year == 2026 && items[0].rating == 7.4)
    #expect(items[0].score == DoubanRating.Score(value: 7.4, count: 28478))
    #expect(items[0].cover?.absoluteString == "https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2934286660.jpg")
    #expect(items[1].mediaType == .tv && items[1].cover?.lastPathComponent == "p2936709341.jpg")
    #expect(items[2].rating == nil)
    #expect(items[2].cover?.lastPathComponent == "n.jpg")
    #expect(throws: (any Error).self) { try DoubanCatalog.parse(Data(#"{"msg":"invalid_request_1284","code":1287}"#.utf8)) }
}
