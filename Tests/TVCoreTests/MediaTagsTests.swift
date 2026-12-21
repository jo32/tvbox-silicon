import Testing
@testable import TVCore

private func badges(_ name: String) -> [String] { MediaTags(name).badges.map(\.text) }

// Names from the feedback (#2111, #1258, #620) and common release names.
@Test func mediaTagsReadReleaseNames() {
    #expect(badges("[22.0GB]Thunderbolts.2025.2160p.WEB-DL.HDR10.H.265.DDP5.1.Atmos.mkv") == ["4K", "HDR10", "Dolby Atmos", "H.265"])
    #expect(badges("[5.6GB]Blossom.in.Darkness.2026.S01E17.2160p.HQ.WEB-DL.60fps.H.265.AAC.mp4") == ["4K", "60FPS", "H.265"])
    #expect(badges("[5.0GB]Still.A.Family.2026.S01E13.2160p.WEB-DL.60fps.H.265.AV3A5.1.4.mp4") == ["4K", "Audio Vivid", "60FPS", "H.265"])
    #expect(badges("S01E25.2026.2160p.60fps.WEB-DL.HDR.Vivid.H.265.10bit.AAC.mkv") == ["4K", "HDR Vivid", "60FPS", "H.265"])
    #expect(badges("[1.8GB]S01E02_4K_HDR_60fps.mp4") == ["4K", "HDR", "60FPS"])
    #expect(badges("Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.DV.HDR10.HEVC.TrueHD.7.1.Atmos-FGT.mkv")
            == ["4K", "Dolby Vision", "Dolby Atmos", "REMUX", "H.265"])
    #expect(badges("Movie.2023.1080p.BluRay.x264.DTS-HD.MA.5.1.mkv") == ["1080P", "DTS-HD", "H.264"])
    #expect(badges("Movie.2023.2160p.WEB-DL.HDR10+.DTS-X.AV1.mkv") == ["4K", "HDR10+", "DTS:X", "AV1"])
    #expect(badges("Show.S01E01.1080p.WEB-DL.DDP5.1.H.264.mkv") == ["1080P", "DD+", "H.264"])
    #expect(badges("Show.S01E01.2160p.HLG.mkv") == ["4K", "HLG"])
    #expect(badges("Show.S01E01.2160p60.HEVC.mkv") == ["4K", "60FPS", "H.265"])
}

@Test func mediaTagsReadChineseTags() {
    #expect(badges("流浪地球2【4K 杜比视界 杜比全景声 60帧】") == ["4K", "Dolby Vision", "Dolby Atmos", "60FPS"])
    #expect(badges("某剧 菁彩HDR 菁彩声") == ["HDR Vivid", "Audio Vivid"])
    #expect(MediaTags("蓝光原盘").source == .disc)
    #expect(MediaTags("[1.7GB]E02.iso").source == .disc)
}

@Test func mediaTagsLeaveOtherWordsAlone() {
    for name in ["第1集", "01", "正片", "S01E04K", "24K纯金", "Movie.HDRip.mkv", "DVD", "第10集 60M", "Avatar.2009.mkv",
                 "高清", "HD国语", "Show.25fps.mkv", "DTSC", "AVCHD"] {
        #expect(MediaTags(name).isEmpty, "\(name)")
    }
}

@Test func mediaTagsKeepTheBestOfSeveral() {
    let line = ["E01.1080p.mkv", "E01.2160p.DV.mkv", "E02.2160p.HDR10.Atmos.mkv"].map(MediaTags.init)
    #expect(MediaTags.best(line).badges.map(\.text) == ["4K", "Dolby Vision", "Dolby Atmos"])
    #expect(MediaTags.best([]).isEmpty)
}

@Test func mediaBadgesHaveShortWordsForTightRows() {
    #expect(MediaTags("DoVi.Atmos").badges.map(\.short) == ["DV", "Atmos"])
}

@Test func episodeDetailsCarryBadgesUnlessTurnedOff() {
    let name = "[5.2GB]The.Silent.Storm.2026.S01E01.2160p.WEB-DL.DV.H.265.DDP5.1.Atmos.mkv"
    let detail = EpisodeFileInfo.detail(name, besides: "第1集", badges: true)
    #expect(detail?.badges.map(\.text) == ["4K", "Dolby Vision", "Dolby Atmos", "H.265"])
    #expect(detail?.size == "5.2G")
    #expect(detail?.text == "4K · 5.2G")
    #expect(detail?.plain == "4K · Dolby Vision · Dolby Atmos · H.265 · 5.2G")
    let off = EpisodeFileInfo.detail(name, besides: "第1集", badges: false)
    #expect(off?.badges.isEmpty == true)
    #expect(off?.plain == "4K · 5.2G")
    // Badges alone make a line; with them off the name has none.
    #expect(EpisodeFileInfo.detail("S01E01.DV.Atmos.mkv", besides: "第1集", badges: true)?.plain == "Dolby Vision · Dolby Atmos")
    #expect(EpisodeFileInfo.detail("S01E01.DV.Atmos.mkv", besides: "第1集", badges: false) == nil)
    #expect(EpisodeFileInfo.detail("第1集", badges: true) == nil)
}

@Test func episodeDetailsDoNotRepeatTheLabel() {
    // The label of one of two copies says its tag already.
    #expect(EpisodeFileInfo.detail("E01.2160p.HDR10.mkv", besides: "第1集 · HDR10", badges: true)?.badges.map(\.text) == ["4K"])
    #expect(EpisodeFileInfo.detail("E01.2160p.HDR10.mkv", besides: "第1集 · 2160p", badges: true)?.badges.map(\.text) == ["HDR10"])
    #expect(EpisodeFileInfo.detail("[1.7GB]10_4K_HDR.mkv", besides: "第10集 · 4K", badges: true)?.badges.map(\.text) == ["HDR"])
    // A file name shown whole keeps every badge.
    let whole = "[1.7GB]10_4K_HDR.mkv"
    #expect(EpisodeFileInfo.detail(whole, besides: whole, badges: true)?.badges.map(\.text) == ["4K", "HDR"])
}

@Test func lineTagsSumUpEachLine() {
    let episodes = [
        Episode(id: "a", name: "第1集", address: "a", flag: "4K"),
        Episode(id: "b", name: "S01E01.1080p.mkv", address: "b", flag: "夸克"),
        Episode(id: "c", name: "S01E02.2160p.DV.mkv", address: "c", flag: "夸克"),
        Episode(id: "d", name: "第1集", address: "d", flag: "高清"),
    ]
    let lines = EpisodeFileInfo.lineTags(episodes)
    #expect(lines["4K"]?.badges.map(\.text) == ["4K"])
    #expect(lines["夸克"]?.badges.map(\.text) == ["4K", "Dolby Vision"])
    #expect(lines["高清"] == nil)
}

@Test func mediaTagsReadOnlyHighFrameRates() {
    #expect(MediaTags("Show.S01E01.1080p.23.976fps.mkv").frameRate == nil)
    #expect(MediaTags("Show.S01E01.1080p.29.97fps.mkv").frameRate == nil)
    #expect(MediaTags("Show.S01E01.2160p.120fps.mkv").frameRate == 120)
    #expect(MediaTags("某剧 50帧").frameRate == 50)
}

@Test func mediaBadgeKindsTurnOffOneByOne() {
    let all = MediaTags("Movie.2024.2160p.WEB-DL.DV.HDR10.HEVC.TrueHD.7.1.Atmos.REMUX.mkv").badges
    #expect(all.map(\.text) == ["4K", "Dolby Vision", "Dolby Atmos", "REMUX", "H.265"])
    // Nothing turned off: every badge shows, as before the kinds could be chosen.
    #expect(MediaBadgeSetting.shown(all, hidden: []) == all)
    let hidden = MediaBadgeSetting.hidden("codec, source,unknown")
    #expect(hidden == [.codec, .source])
    #expect(MediaBadgeSetting.shown(all, hidden: hidden).map(\.text) == ["4K", "Dolby Vision", "Dolby Atmos"])
    // The saved list round-trips in the badges' order, whatever order it was picked in.
    #expect(MediaBadgeSetting.text([.codec, .resolution]) == "resolution,codec")
    #expect(MediaBadgeSetting.hidden(MediaBadgeSetting.text(hidden)) == hidden)
}
