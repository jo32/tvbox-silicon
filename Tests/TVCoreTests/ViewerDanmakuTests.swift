import Foundation
import Testing
@testable import TVCore

private func context(_ video: String, _ episode: String, source: String = "a", year: String? = nil) -> PlaybackHistoryContext {
    var context = PlaybackHistoryContext(origin: URL(string: "https://example.com")!, sourceKey: source, sourceName: "S", videoID: "1", videoName: video, poster: nil,
                                         episodeID: "e", episodeName: episode, episodeFlag: "f")
    context.year = year
    return context
}

@Test func viewerDanmakuFindsOneEpisodeUnderAnySourcesNames() throws {
    let plain = try #require(ViewerDanmaku.Video(context("庆余年 第二季", "第17集")))
    #expect(plain.title?.count == 32 && plain.title?.allSatisfy(\.isHexDigit) == true)
    #expect(plain.work == nil)
    for (video, episode) in [("庆余年第二季", "17"), ("庆余年 第2季", "[6.5GB]Joy.of.Life.S02E17.2160p.mp4"), ("庆余年", "第2季-17-4K")] {
        #expect(ViewerDanmaku.Video(context(video, episode, source: "other"))?.title == plain.title, "\(video) \(episode)")
    }
    // Another season, another episode, another part of it.
    let others = [("庆余年", "第17集"), ("庆余年 第二季", "第18集"), ("庆余年 第二季", "第17集(上)")]
    #expect(Set(others.compactMap { ViewerDanmaku.Video(context($0.0, $0.1))?.title } + [plain.title!]).count == 4)
    // Nothing to tell a video by.
    #expect(ViewerDanmaku.Video(context("4K", "video.mkv", source: CloudFiles.sourceKey)) == nil)
}

@Test func viewerDanmakuNamesAMatchedVideoByItsTMDBNumber() {
    let show = context("Game of Thrones", "第3集")
    #expect(ViewerDanmaku.Video(show, media: .init(tmdbID: 1399, season: 1, episode: 3, duration: 1))?.work == "tv:1399/1/3")
    #expect(ViewerDanmaku.Video(show, media: .init(tmdbID: 603, isMovie: true, duration: 1))?.work == "movie:603")
    #expect(ViewerDanmaku.Video(show, media: .init(tmdbID: 1399, duration: 1))?.work == nil)
}

@Test func viewerDanmakuJoinOtherCommentsByTime() {
    let comments = [ViewerDanmaku.Comment(id: "b", at: 9, text: "later", color: 1, by: "x"), .init(id: "a", at: 2, text: "first", color: 2, by: "y"),
                    .init(id: "c", at: 5, text: "own", color: 3, by: "y")]
    let shown = ViewerDanmaku.rendered(comments, mine: ["c"], hidden: ["y"])
    // Someone hidden is gone, except what this device sent.
    #expect(shown.map(\.text) == ["own", "later"] && shown[0].viewer?.mine == true && shown[1].viewer?.mine == false)
    let others = [1.0, 5, 6].map { Danmaku(time: $0, position: .scroll, text: "\($0)") }
    #expect(ViewerDanmaku.merge(others, shown).map(\.text) == ["1.0", "5.0", "own", "6.0", "later"])
    #expect(ViewerDanmaku.merge([], shown) == shown && ViewerDanmaku.merge(others, []) == others)
}

@Test func fewerCommentsKeepTheOneJustSent() {
    let busy = (0..<20).map { Danmaku(time: Double($0) / 100, position: .scroll, text: "word \($0)") }
    let own = Danmaku(time: 0.2, position: .scroll, color: 0xFE0302, text: "word 1", viewer: .init(id: "m", by: "z", mine: true))
    let shown = DanmakuFilter(colors: false, density: .fewest).apply(busy + [own])
    #expect(shown.count == 3 && shown.last?.viewer?.mine == true)
}

@Test func viewerDanmakuRefusalsSayWhy() {
    #expect(ViewerDanmaku.failure(status: 400, code: "text_refused") as? ViewerDanmaku.Failure == .refused)
    #expect(ViewerDanmaku.failure(status: 409, code: "duplicate") as? ViewerDanmaku.Failure == .duplicate)
    #expect(ViewerDanmaku.failure(status: 403, code: "muted", until: 5) as? ViewerDanmaku.Failure == .muted(until: Date(timeIntervalSince1970: 5)))
    #expect(ViewerDanmaku.failure(status: 401, code: "signed_out") as? AccountService.Failure == .signedOut)
    #expect(ViewerDanmaku.failure(status: 500, code: "") as? ViewerDanmaku.Failure == .failed)
}

@Test func viewerDanmakuLeavesAServerWithoutThemAlone() throws {
    let name = "viewer-danmaku-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name)), now = Date()
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(ViewerDanmaku.mayAsk(now: now, defaults: defaults))
    ViewerDanmaku.answered(open: false, now: now, defaults: defaults)
    #expect(!ViewerDanmaku.mayAsk(now: now.addingTimeInterval(3600), defaults: defaults) && !defaults.bool(forKey: ViewerDanmaku.openKey))
    #expect(ViewerDanmaku.mayAsk(now: now.addingTimeInterval(7 * 3600), defaults: defaults))
    ViewerDanmaku.answered(open: true, now: now, defaults: defaults)
    #expect(ViewerDanmaku.mayAsk(now: now.addingTimeInterval(60), defaults: defaults) && defaults.bool(forKey: ViewerDanmaku.openKey))
}
