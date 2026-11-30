import Foundation
import Testing
@testable import TVCore

private func key(_ episode: String) -> String {
    DanmakuResolver.episodeKey(PlaybackHistoryContext(origin: URL(string: "https://example.com/config")!, sourceKey: "s", sourceName: "S",
        videoID: "v", videoName: "测试剧", episodeID: episode, episodeName: episode, episodeFlag: "line"))
}

@Test func splitEpisodesKeepTheirOwnDanmakuKeys() {
    #expect(key("第1集(上)") != key("第1集(下)"))
    #expect(key("第3集前篇") != key("第3集后篇"))
    #expect(key("第1集（上）") == key("第1集(上)"))
}

@Test func otherTitleTextStillNamesTheSameEpisode() {
    #expect(key("第01集") == "episode:1")
    #expect(key("第1集") == "episode:1")
    #expect(key("狂飙 第1集") == "episode:1")
    #expect(key("第1集 HD") == "episode:1")
    #expect(key("EP01") == key("第1集"))
}
