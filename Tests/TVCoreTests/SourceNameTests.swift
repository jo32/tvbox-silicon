import Testing
@testable import TVCore

/// Source names shown without their file extension (#8607).
struct SourceNameTests {
    @Test func aSourceFileExtensionComesOff() {
        #expect(SourceName.shown("红果短剧.yxjs") == "红果短剧")
        #expect(SourceName.shown("半糖直播18.py") == "半糖直播18")
        #expect(SourceName.shown("官方聚合.json") == "官方聚合")
        #expect(SourceName.shown("直播.m3u") == "直播")
    }

    @Test func otherNamesStayAsTheyAre() {
        #expect(SourceName.shown("蝴蝶影视") == "蝴蝶影视")
        #expect(SourceName.shown("Node.js 源") == "Node.js 源")
        #expect(SourceName.shown(".py") == ".py")
        #expect(SourceName.shown("example.com") == "example.com")
    }
}
