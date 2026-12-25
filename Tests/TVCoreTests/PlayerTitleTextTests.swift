import Foundation
import Testing
@testable import TVCore

private func title(_ video: String, _ episode: String, label: String? = nil, episodeTitle: String? = nil, keepsFileName: Bool = false,
                   named lines: Set<String> = []) -> PlayerTitleText {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Movies",
                           videoID: "v", videoName: video, episodeID: "e", episodeName: episode, episodeFlag: "line")
        .playerTitleText(linesNamedAfterFirstEpisode: lines, label: label, episodeTitle: episodeTitle, keepsFileName: keepsFileName, language: "zh-Hans")
}

@Test func playerTitleSaysTheNumberAndTitleOfAFileNameEpisode() {
    // A drive line's file name (#9446), its season kept.
    #expect(title("心诉", "[1.44GB]心诉 S01E02 - 第02集 - 4K.HDR.HEVC.mp4", episodeTitle: "重逢") == PlayerTitleText(name: "心诉", detail: "第2集 · 重逢"))
    #expect(title("Show", "S02E05.2160p.WEB-DL.mkv").whole == "Show · S2 第5集")
    #expect(title("Show", "1", episodeTitle: "Pilot").whole == "Show · 第1集 · Pilot")
    #expect(title("Show", "第02集", episodeTitle: " ").whole == "Show · 第02集")
    // The line's label, where the name alone doesn't tell.
    #expect(title("Show", "14_4K-1.Show.HEVC.mkv", label: "第14集", episodeTitle: "Two").whole == "Show · 第14集 · Two")
    // A title the name already says isn't said twice.
    #expect(title("Show", "第3集 重逢", episodeTitle: "重逢").whole == "Show · 第3集 重逢")
}

@Test func playerTitleKeepsAFileNameThatTellsNoEpisode() {
    let file = "Movie.2026.2160p.WEB-DL.mkv"
    #expect(title("Movie", file, episodeTitle: "Wrong") == PlayerTitleText(name: "Movie", detail: file))
    #expect(title("Downloads", "Show.S01E05.mkv", keepsFileName: true).detail == "Show.S01E05.mkv")
    // A name with a dot of its own stays whole.
    #expect(title("A · B", "Pilot") == PlayerTitleText(name: "A · B", detail: "Pilot"))
    #expect(title("第1集", "第1集").whole == "第1集")
    #expect(title("Show", "").whole == "Show")
    #expect(title("The Garden", "The River", named: ["line"]) == PlayerTitleText(name: "The River"))
}

/// A film's one file named after the film (#9524): the name once, wherever its size stands.
@Test func playerTitleLeavesOutAFileNamedAfterItsVideo() {
    #expect(title("以他人之名", "以他人之名.mp4 [16.39GB]") == PlayerTitleText(name: "以他人之名"))
    #expect(title("以他人之名", "[16.39GB] 以他人之名.mkv") == PlayerTitleText(name: "以他人之名"))
    #expect(title("Movie", "movie.MP4") == PlayerTitleText(name: "Movie"))
    // Anything more the file's name says stays, and so does an episode's number.
    #expect(title("以他人之名", "以他人之名.导演剪辑版.mp4 [16.39GB]").detail == "以他人之名.导演剪辑版.mp4 [16.39GB]")
    #expect(title("Show", "Show.S01E02.mp4 [1.2GB]").detail == "第2集")
    // A tag that isn't a size is part of the name.
    #expect(title("Movie", "Movie.mp4 [CC]").detail == "Movie.mp4 [CC]")
}
