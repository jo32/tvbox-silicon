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
