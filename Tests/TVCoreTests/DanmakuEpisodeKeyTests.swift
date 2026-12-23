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

/// #8726: a variety show's halves and other cuts share an episode's number, never its comments.
@Test func varietyShowCutsNeverShareComments() {
    func asked(_ name: String) -> String {
        let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/config")!, sourceKey: "s", sourceName: "S",
            videoID: "v", videoName: "喜人奇妙夜3", episodeID: name, episodeName: name, episodeFlag: "line")
        return DanmakuQuery(context).context(context).episodeName
    }
    let half = asked("[6.1GB]2026.12.12-第一期下-4K.mp4【喜..人.奇.妙.夜(三)】")
    #expect(half == "第1集(下)" && CatPawDanmaku.episode(half) == "第1期下")
    #expect(CatPawDanmaku.episode("第1集") == "第1集" && CatPawDanmaku.episode("20261212下") == "20261212下")
    #expect(CatPawDanmaku.episode(asked("第1期纯享版")) == nil && CatPawDanmaku.episode(asked("[2GB]第一期上 加更.mp4")) == nil)
    #expect(CatPawDanmaku.episode("花絮 01") == nil)
    let titles = ["第1期上", "第1期下", "第1期纯享版", "第1期加更", "第2期", "第2期纯享版", "第3期加更"]
    let episodes = titles.map { CatalogDanmakuEpisode(id: $0, title: $0) }
    func found(_ name: String) -> String? { CatalogDanmakuMatcher.episode(name: asked(name), in: episodes)?.id }
    #expect(found("第1期下") == "第1期下" && found("第1期纯享") == "第1期纯享版" && found("[2GB]第一期加更.mp4") == "第1期加更")
    #expect(found("第2期") == "第2期")
    #expect(found("第3期") == nil && found("第2期加更") == nil && found("第1期") == nil)
    #expect(Set(["第1期", "第1期纯享版", "第1期加更", "第1期上加更"].map(key)).count == 4)
    // A series' episode released early is that episode.
    #expect(key("第30集（加更）") == key("第30集"))
    // A drive folder's note after the file name is not this episode's cut or kind: 纯享/花絮 in
    // the note must not turn a main episode into the pure cut or an extra with no comments.
    #expect(asked("04.mkv【01 第一季 纯享合集】") == "第4集")
    #expect(asked("[2GB]第4期.mp4【花絮合集】") == "第4集")
    #expect(key("第4期.mp4【纯享合集】") == key("第4期"))
}
