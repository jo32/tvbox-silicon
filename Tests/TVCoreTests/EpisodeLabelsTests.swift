import Foundation
import Testing
@testable import TVCore

// Names below are real netdisk and magnet lines, fetched for #318.

private func labels(_ names: [String], language: String = "zh-Hans") -> [String]? {
    EpisodeLabels.labels(names: names, language: language)
}

@Test func episodeLabelsReadSeasonEpisodeMarkersInFileNames() {
    let names = (1...3).map { "[1.\($0)GB] 海市蜃楼.The.Mirage.2025.S01E0\($0).2160p.WEB-DL.H265.DDP5.1.mkv" }
    #expect(labels(names) == ["第1集", "第2集", "第3集"])
    #expect(labels(names, language: "en") == ["Episode 1", "Episode 2", "Episode 3"])
    #expect(labels(["[1.98GB] S02 QYN-S02E01.4K.TGucquark.mkv", "[1.81GB] S02 QYN-S02E02.4K.TGucquark.mkv"]) == ["第1集", "第2集"])
    #expect(labels(["某剧 第十二集 1080p.mp4", "某剧 第十三集 1080p.mp4"]) == ["第12集", "第13集"])
}

@Test func episodeLabelsUseTheNumberThatChangesBetweenNames() {
    #expect(labels(["[1.33GB]HSSL.4K.01.mkv", "[1.31GB]HSSL.4K.02.mkv", "[1.28GB]HSSL.4K.03.mkv"]) == ["第1集", "第2集", "第3集"])
    // Scrambled names, one with a suffix of its own, and one with a marker among plain numbers.
    #expect(labels(["[796.61MB] W‑我DTT鸵N先S 01.mp4", "[859.35MB] W‑我DTT鸵N先S 02.mp4", "[770.75MB] W‑我DTT鸵N先S 09 W.mp4"])
            == ["第1集", "第2集", "第9集"])
    #expect(labels(["[572.10MB]01.mp4", "[539.60MB]02.mp4", "[549.21MB]中字EP5.mp4"]) == ["第1集", "第2集", "第5集"])
}

@Test func episodeLabelsLeaveLinesWithoutATrustworthyNumber() {
    #expect(labels(["第01集", "第02集"]) == nil)
    #expect(labels(["4K国语", "精彩片段"]) == nil)
    #expect(labels(["20251024(第1期(上))", "20251024(第1期(下))"]) == nil)
    #expect(labels(["[5.48GB]Kiss.Me.My.Ghost.Friend.2026.1080p.HamiVideo.WEB-DL.AAC2.0.H.264-HamiltonShare.mkv"]) == nil)
    #expect(labels(["Variety.20251220.1080p.mp4", "Variety.20251227.1080p.mp4"]) == nil)
    #expect(labels(["Movie.2024.2160p.WEB-DL.mkv", "Movie.2025.2160p.WEB-DL.mkv"]) == nil)
    #expect(labels(["电影《神探之痕迹》高能片段释出 深圳站路演", "电影《神探之痕迹》彩蛋片段重磅释出", "“留痕”版预告"]) == nil)
}

@Test func scrambledEpisodeLinesArePutInNumberOrder() {
    func line(_ names: [String]) -> [String] {
        EpisodeLabels.inNumberOrder(names.enumerated().map {
            Episode(id: "0-\($0.offset)", name: $0.element, address: "a\($0.offset)", flag: "夸克原画")
        }).map(\.name)
    }
    // #7550: a drive line came back E01, E08, … — neither ascending nor descending.
    #expect(line(["E01.mp4【LIZOHAI-26】", "E08.mp4【LIZOHAI-26】", "E02.mp4【LIZOHAI-26】", "E03.mp4【LIZOHAI-26】"])
            == ["E01.mp4【LIZOHAI-26】", "E02.mp4【LIZOHAI-26】", "E03.mp4【LIZOHAI-26】", "E08.mp4【LIZOHAI-26】"])
    #expect(line(["第2集", "第10集", "第1集"]) == ["第1集", "第2集", "第10集"])
    #expect(line(["02", "10", "01"]) == ["01", "02", "10"])
    #expect(line(["Show.S01E02.mkv", "Show.S02E01.mkv", "Show.S01E01.mkv"])
            == ["Show.S01E01.mkv", "Show.S01E02.mkv", "Show.S02E01.mkv"])
    // Two copies of one episode stay in the source's relative order.
    #expect(line(["E02 4K.mkv", "E01.mkv", "E02 1080p.mkv"]) == ["E01.mkv", "E02 4K.mkv", "E02 1080p.mkv"])
}

@Test func episodeLabelsNeverReadACodecAsAnEpisode() {
    // #9968: the film's name ends with its codec, and the player's title said 第265集.
    let film = "复.联.4.(2019).Encore.2160p.Disney+.WEB-DL.DD5.1.Atmos.DV.HDR.H.265.mkv【F 复C----者联M5 (2026)/妇-连-1-4部/妇-连 4】"
    #expect(EpisodeLabels.historyLabel(film, language: "zh-Hans") == film)
    #expect(labels([film]) == nil)
    // Two copies that differ only in it.
    #expect(labels(["Encore.2160p.WEB-DL.H.264.mkv", "Encore.2160p.WEB-DL.H.265.mkv"]) == nil)
    #expect(labels(["Encore.2160p.WEB-DL.x264.mkv", "Encore.2160p.WEB-DL.x265.mkv"]) == nil)
    // Episodes beside a codec, and a real episode 265, are still read.
    #expect(labels(["Show.H.265.01.mkv", "Show.H.265.02.mkv"]) == ["第1集", "第2集"])
    #expect(EpisodeLabels.historyLabel("Show.265.mkv", language: "zh-Hans") == "第265集")
}
