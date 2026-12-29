import Foundation
import Testing
@testable import TVCore

private func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

@Test func videoInfoNamesTheFormatSizeRateAndRange() {
    var info = PlaybackInfo()
    #expect(info.video == nil && info.audio == nil && info.network(language: "en") == nil && info.isEmpty)
    info.videoCodec = code("hvc1"); info.width = 3840; info.height = 2160; info.frameRate = 23.976
    info.transferFunction = "SMPTE_ST_2084_PQ"
    #expect(info.video == "HEVC · 3840×2160 · 23.98 fps · HDR10")
    info.videoCodec = code("dvh1")
    #expect(info.video == "Dolby Vision (HEVC) · 3840×2160 · 23.98 fps")
    info.videoCodec = code("avc1"); info.width = 1920; info.height = 1080; info.frameRate = 25; info.transferFunction = "ITU_R_709_2"
    #expect(info.video == "H.264 · 1920×1080 · 25 fps")
    info.transferFunction = "ITU_R_2100_HLG"; info.frameRate = 0
    #expect(info.video == "H.264 · 1920×1080 · HLG")
    info.videoCodec = nil; info.transferFunction = nil; info.frameRate = .nan
    #expect(info.video == "1920×1080")
    #expect(PlaybackInfo.videoName(code("xyz ")) == "XYZ")
    #expect(PlaybackInfo.videoName(0x0000_0001) == "0x00000001")
}

@Test func audioInfoNamesTheCodecRateAndChannels() {
    var info = PlaybackInfo()
    info.audioCodec = code("aac "); info.sampleRate = 48_000; info.channels = 2
    #expect(info.audio == "AAC · 48 kHz · 2.0")
    info.audioCodec = code("ec-3"); info.sampleRate = 44_100; info.channels = 6
    #expect(info.audio == "Dolby Digital Plus · 44.1 kHz · 5.1")
    info.audioCodec = code(".mp3"); info.sampleRate = nil; info.channels = 3
    #expect(info.audio == "MP3 · 3 ch")
}

@Test func networkInfoShowsTheBitrateAndDownloadSpeed() {
    var info = PlaybackInfo()
    info.bitrate = 4_230_000; info.download = 1_310_000
    #expect(info.network(language: "en") == "Bitrate 4.2 Mb/s · Download 1.3 MB/s")
    #expect(info.network(language: "zh-Hans") == "码率 4.2 Mb/s · 下载 1.3 MB/s")
    info.bitrate = 850_000; info.download = 0
    #expect(info.network(language: "en") == "Bitrate 850 kb/s · Download 0 KB/s")
    info.bitrate = nil
    #expect(info.network(language: "en") == nil)
    info.download = 640_000
    #expect(info.network(language: "en") == "Download 640 KB/s")
    info.bitrate = 120_400_000; info.download = nil
    #expect(info.network(language: "en") == "Bitrate 120 Mb/s")
    // A download or local file reads off disk: the line says Local, never a download speed (#10704).
    info.bitrate = 1_700_000; info.download = 9_100_000; info.local = true
    #expect(info.network(language: "en") == "Bitrate 1.7 Mb/s · Local")
    #expect(info.network(language: "zh-Hans") == "码率 1.7 Mb/s · 本地")
    for language in L10n.supportedLanguages where language != "en" {
        #expect(L10n.text("Show Video Info", language: language) != "Show Video Info")
        #expect(L10n.text("Bitrate %@", "x", language: language) != "Bitrate x")
        #expect(L10n.text("Download %@", "x", language: language) != "Download x")
    }
}

@Test func badgesShowDecodingFormatRangeSizeAndRate() {
    var info = PlaybackInfo()
    #expect(info.badges.isEmpty)
    info.videoCodec = code("hvc1"); info.width = 1920; info.height = 1080; info.frameRate = 23.976; info.hardwareDecoding = true
    #expect(info.badges == ["HW", "H265", "1080P", "24FPS"])
    info.width = 3840; info.height = 1600; info.transferFunction = "SMPTE_ST_2084_PQ"
    #expect(info.badges == ["HW", "HDR10", "H265", "4K", "24FPS"])
    // Dolby Vision: a DV tag before its base layer's codec, never HDR10 beside it.
    info.videoCodec = code("dvh1")
    #expect(info.badges == ["HW", "DV", "H265", "4K", "24FPS"])
    // Profile 8 rides on hvc1 with Dolby Vision's box; MiraPlay's "HW DV P8 H265 4K 24FPS 25Mbps".
    info.videoCodec = code("hvc1"); info.dolbyVisionProfile = 8; info.bitrate = 25_200_000
    #expect(info.badges == ["HW", "DV P8", "H265", "4K", "24FPS", "25Mbps"])
    #expect(info.video == "Dolby Vision 8 (HEVC) · 3840×1600 · 23.98 fps")
    // Profile 7 served as 8.1, or as its HDR10 base when converted.
    info.droppedDolbyVisionProfile = 7
    #expect(info.badges == ["HW", "DV P7→P8.1", "H265", "4K", "24FPS", "25Mbps"])
    info.dolbyVisionProfile = nil; info.droppedDolbyVisionProfile = 7; info.bitrate = 2_460_000
    #expect(info.badges == ["HW", "DV P7→HDR10", "H265", "4K", "24FPS", "2.5Mbps"])
    info.droppedDolbyVisionProfile = nil; info.bitrate = 850_000
    #expect(info.badges.last == "850Kbps")
    info.bitrate = nil
    info.videoCodec = code("av01"); info.hardwareDecoding = false; info.transferFunction = "ITU_R_2100_HLG"
    info.width = 1280; info.height = 720; info.frameRate = 29.97
    #expect(info.badges == ["SW", "HLG", "AV1", "720P", "30FPS"])
    // Smooth Motion draws 60 frames a second (#519).
    info.smoothedFrameRate = 60
    #expect(info.badges.last == "30→60FPS")
    // The info panel says the same, so it doesn't read as if Smooth Motion did nothing (#8563).
    #expect(info.video?.contains("29.97→60 fps") == true)
    info.frameRate = 60
    #expect(info.badges.last == "60FPS")
    #expect(info.video?.contains("60 fps") == true && info.video?.contains("→") != true)
    info.videoCodec = code("avc1"); info.hardwareDecoding = nil; info.transferFunction = nil
    info.width = 2560; info.height = 1440; info.frameRate = nil
    #expect(info.badges == ["H264", "2K"])
    info.width = 854; info.height = 480
    #expect(info.badges == ["H264", "480P"])
    // No decoding tag without a video format to tell it from.
    info.videoCodec = nil; info.hardwareDecoding = true
    #expect(info.badges == ["480P"])
}

/// Dolby Vision 7 says which enhancement layer it has (FEL or MEL) and what became of it: both layers composed, made
/// 8.1, or its HDR10 base alone; the badge packs' Dolby Vision 7 pictures match each of these tags.
@Test func dolbyVision7TellsItsLayerAndWhatPlays() throws {
    var info = PlaybackInfo()
    info.videoCodec = code("hvc1"); info.width = 3840; info.height = 2160; info.frameRate = 23.976; info.hardwareDecoding = true
    info.transferFunction = "SMPTE_ST_2084_PQ"
    info.dolbyVisionLayer = "FEL"; info.droppedDolbyVisionProfile = 7
    // The base layer alone (mpv; AVPlayer converting the picture).
    #expect(info.badges == ["HW", "DV P7 FEL→HDR10", "H265", "4K", "24FPS"])
    #expect(info.video?.hasPrefix("Dolby Vision 7 FEL→HDR10 (HEVC) · 3840×2160") == true)
    // 8.1: the base layer and the converted RPU.
    info.dolbyVisionProfile = 8
    #expect(info.badges == ["HW", "DV P7 FEL→P8.1", "H265", "4K", "24FPS"])
    #expect(info.video == "Dolby Vision 7 FEL→8.1 (HEVC) · 3840×2160 · 23.98 fps")
    // Both layers composed (AetherEngine's dual-layer route).
    info.dolbyVisionComposed = true
    #expect(info.badges == ["HW", "DV P7 FEL", "H265", "4K", "24FPS"])
    #expect(info.video == "Dolby Vision 7 FEL (HEVC) · 3840×2160 · 23.98 fps")
    info.dolbyVisionComposed = false; info.dolbyVisionLayer = "MEL"
    #expect(info.badges[1] == "DV P7 MEL→P8.1")
    // A layer that isn't known yet says nothing of it.
    info.dolbyVisionLayer = nil
    #expect(info.badges[1] == "DV P7→P8.1")
    // Converted to SDR (a screen without HDR): AVPlayer's H.264 copy of the base layer.
    info.dolbyVisionLayer = "FEL"; info.dolbyVisionProfile = nil; info.videoCodec = code("avc1"); info.transferFunction = "ITU_R_709_2"
    #expect(info.badges[1] == "DV P7 FEL→SDR" && info.badges[2] == "H264")
    info.videoCodec = code("hvc1"); info.transferFunction = "SMPTE_ST_2084_PQ"
    // The default badge pack's patterns (streambridge badges-noframe.json): profile 7, never 8, HDR10 or AVC.
    let pack = #"""
    {"groups": [{"id": "video-tech", "name": "HDR"}, {"id": "video-codec", "name": "Codec"}], "filters": [
     {"type": "filter", "id": "p7", "name": "DV P7", "groupId": "video-tech", "isEnabled": true, "imageURL": "https://example.com/p7.png",
      "pattern": "(?i)(?:\\bdv\\b|\\bdovi\\b|\\bdolby(?:[\\s._-]|%20)?vision\\b)(?:[\\s._-]|%20)*(?:p(?:rofile)?(?:[.\\s_-]|%20)?0?7|0?7)(?![0-9])"},
     {"type": "filter", "id": "p8", "name": "DV P8", "groupId": "video-tech", "isEnabled": true, "imageURL": "https://example.com/p8.png",
      "pattern": "(?i)(?:\\bdv\\b|\\bdovi\\b|\\bdolby(?:[\\s._-]|%20)?vision\\b)(?:[\\s._-]|%20)*(?:p(?:rofile)?(?:[.\\s_-]|%20)?0?8|0?8)(?![0-9])"},
     {"type": "filter", "id": "hdr10", "name": "HDR10", "groupId": "video-tech", "isEnabled": true, "imageURL": "https://example.com/hdr10.png",
      "pattern": "(?:(?:[._\\[(-]|%5[Bb]|%28)|%20)(?:HDR|hdr)[._-]?10(?![A-Za-z0-9])"},
     {"type": "filter", "id": "hevc", "name": "HEVC", "groupId": "video-codec", "isEnabled": true, "imageURL": "https://example.com/hevc.png",
      "pattern": "(?i)\\b(hevc|h(?:[\\s._-]|%20)?265|x265)\\b"},
     {"type": "filter", "id": "avc", "name": "AVC", "groupId": "video-codec", "isEnabled": true, "imageURL": "https://example.com/avc.png",
      "pattern": "(?i)\\b(avc|h(?:[\\s._-]|%20)?264|x264)\\b"}]}
    """#
    let badges = try BadgePack(data: Data(pack.utf8))
    for (composed, dropped, profile) in [(true, 7, Int?.none), (false, 7, 8), (false, 7, nil)] {
        info.dolbyVisionLayer = "FEL"; info.dolbyVisionComposed = composed; info.droppedDolbyVisionProfile = dropped
        info.dolbyVisionProfile = profile
        let text = BadgePack.text(episode: "FEL_test_for_AVS.mkv", line: nil, address: nil, tags: info.badges, sound: nil)
        #expect(badges.badges(for: text).map(\.id) == ["p7", "hevc"], "\(text)")
    }
}

@Test func dolbyVisionProfileComesFromItsConfigBox() {
    // dvcC payload: version 1.0, then profile (7 bits) and level (6 bits): profile 8, level 6.
    #expect(PlaybackInfo.dolbyVisionProfile(config: Data([1, 0, 0x10, 0x35, 0x10])) == 8)
    #expect(PlaybackInfo.dolbyVisionProfile(config: Data([1, 0, 0x0A, 0x35, 0x10])) == 5)
    #expect(PlaybackInfo.dolbyVisionProfile(config: Data([1, 0, 0x0E, 0x35, 0x10])) == 7)
    #expect(PlaybackInfo.dolbyVisionProfile(config: Data([1, 0])) == nil)
}

@Test func enhancementAndFileSizeTags() {
    var info = PlaybackInfo()
    info.videoCodec = code("avc1"); info.hardwareDecoding = true; info.width = 1280; info.height = 720; info.frameRate = 23.976
    #expect(info.badges == ["HW", "H264", "720P", "24FPS"])
    // Upscaled (#3646): the upscaler follows the picture's own size; Smooth Motion keeps its rate tag.
    info.upscaler = "Anime4K"; info.smoothedFrameRate = 60
    #expect(info.badges == ["HW", "H264", "720P", "Anime4K", "24→60FPS"])
    info.upscaler = "SR"; info.smoothedFrameRate = nil; info.convertedToHDR = true
    #expect(info.badges == ["HW", "SDR→HDR", "H264", "720P", "SR", "24FPS"])
    // A real HDR range is the picture's own; conversion never runs on one.
    info.transferFunction = "SMPTE_ST_2084_PQ"
    #expect(info.badges[1] == "HDR10")
    info.transferFunction = nil; info.convertedToHDR = false; info.upscaler = nil
    // The file's size last (#3636), in decimal units.
    #expect(info.file(language: "en") == nil)
    info.fileSize = 12_345_678_901
    #expect(info.badges.last == "12.3GB")
    #expect(info.file(language: "en") == "File Size 12.3 GB")
    #expect(info.file(language: "zh-Hans") == "文件大小 12.3 GB")
    info.fileSize = 850_400_000
    #expect(info.badges.last == "850MB")
    info.fileSize = 123_456_000_000
    #expect(info.badges.last == "123GB")
    info.fileSize = 0
    #expect(info.badges.last == "24FPS" && info.file() == nil)
    #expect(PlaybackInfo().isEmpty)
    var sized = PlaybackInfo(); sized.fileSize = 2_000_000_000
    #expect(!sized.isEmpty)
}

/// #3935: each tag knows what it tells, so a style can hide some, and the style round-trips through user defaults.
@Test func tagStyleHidesKindsAndIsSaved() throws {
    var info = PlaybackInfo()
    info.videoCodec = code("hvc1"); info.width = 3840; info.height = 2160; info.frameRate = 24; info.hardwareDecoding = true
    info.transferFunction = "SMPTE_ST_2084_PQ"; info.bitrate = 25_000_000; info.fileSize = 12_300_000_000
    #expect(info.tags.map(\.kind) == [.decoding, .range, .codec, .resolution, .frameRate, .bitrate, .fileSize])
    #expect(info.badges == info.tags.map(\.text))
    let style = PlaybackTagStyle(look: .colors, size: .large, hidden: [.bitrate, .fileSize])
    #expect(style.shown(info.tags).map(\.text) == ["HW", "HDR10", "H265", "4K", "24FPS"])
    #expect(PlaybackTagStyle.text(style.hidden) == "bitrate,fileSize")
    #expect(PlaybackTagStyle.hidden("fileSize, nonsense,decoding") == [.fileSize, .decoding])

    let defaults = try #require(UserDefaults(suiteName: "tag-style-\(UUID().uuidString)"))
    #expect(PlaybackTagStyle.load(defaults) == PlaybackTagStyle())
    defaults.set("colors", forKey: PlaybackTagStyle.lookKey); defaults.set("large", forKey: PlaybackTagStyle.sizeKey)
    defaults.set("bitrate,fileSize", forKey: PlaybackTagStyle.hiddenKey)
    #expect(PlaybackTagStyle.load(defaults) == style)
    defaults.set("sparkly", forKey: PlaybackTagStyle.lookKey)
    #expect(PlaybackTagStyle.load(defaults).look == .badges)

    // #6001: badges are a look of their own. No saved look keeps what the viewer saw before: the default pack's
    // badges, or the plain tags when the address was cleared. A picked look stands without deleting the address.
    #expect(PlaybackTagStyle.look(stored: nil, badgeAddress: nil) == .badges)
    #expect(PlaybackTagStyle.look(stored: nil, badgeAddress: "") == .plain)
    #expect(PlaybackTagStyle.look(stored: "capsules", badgeAddress: BadgePack.defaultAddress) == .capsules)
    #expect(PlaybackTagStyle.look(stored: "plain", badgeAddress: BadgePack.defaultAddress) == .plain)
    #expect(PlaybackTagStyle.look(stored: "badges", badgeAddress: "") == .badges)
}

/// #9123: finer badge sizes use the existing setting and preserve the three legacy presets.
@Test func tagStyleSizeSliderPreservesSavedPresets() throws {
    typealias Size = PlaybackTagStyle.Size
    #expect(Size(rawValue: "small")?.scale == 0.85)
    #expect(Size(rawValue: "standard")?.scale == 1)
    #expect(Size(rawValue: "large")?.scale == 1.25)
    #expect(Size.allCases.map(\.percentage) == Array(stride(from: 85.0, through: 150.0, by: 5.0)))
    for value in Size.allCases {
        #expect(Size.nearest(to: value.percentage) == value)
        #expect(Size(rawValue: value.rawValue) == value)
    }
    #expect(Size.nearest(to: 139) == .p140)
    #expect(Size.nearest(to: -100) == .small)
    #expect(Size.nearest(to: 999) == .p150)
    #expect(Size.nearest(to: .nan) == .standard)
    let defaults = try #require(UserDefaults(suiteName: "tag-size-\(UUID().uuidString)"))
    #expect(PlaybackTagStyle.load(defaults).size == .standard)
    for value in Size.allCases {
        defaults.set(value.rawValue, forKey: PlaybackTagStyle.sizeKey)
        #expect(PlaybackTagStyle.load(defaults).size == value)
    }
    for invalid in ["invalid", "999", "nan", "137", "-1"] {
        defaults.set(invalid, forKey: PlaybackTagStyle.sizeKey)
        #expect(PlaybackTagStyle.load(defaults).size == .standard)
    }
}

/// A stream that declares no frame rate is measured, and the measure wanders (#6130): the tag settles on the standard
/// rate it is near and keeps it, instead of going 60FPS, 59FPS and gone, which made a badge pack's 60FPS badge blink.
@Test func aMeasuredFrameRateHoldsSteady() {
    var held: Double?
    var shown: [String] = []
    for reading in [0, 59.2, 58.1, 0, 61.4, 47.0, 60.0] as [Double] {
        held = PlaybackInfo.steadyFrameRate(measured: reading, held: held)
        var info = PlaybackInfo()
        info.frameRate = held
        shown.append(info.tags.first { $0.kind == .frameRate }?.text ?? "-")
    }
    #expect(shown == ["-", "60FPS", "60FPS", "60FPS", "60FPS", "60FPS", "60FPS"])
    // 23.976 and 25 are told apart; a rate no video is made at stands as read until a standard one comes.
    #expect(PlaybackInfo.steadyFrameRate(measured: 23.9, held: nil) == 23.976)
    #expect(PlaybackInfo.steadyFrameRate(measured: 25.3, held: nil) == 25)
    #expect(PlaybackInfo.steadyFrameRate(measured: 15, held: nil) == 15)
    #expect(PlaybackInfo.steadyFrameRate(measured: 0, held: 15) == 15)
    #expect(PlaybackInfo.steadyFrameRate(measured: 29.9, held: 15) == 29.97)
}

@Test func networkSpeedLineFollowsControlsUnlessAlwaysShown() {
    // Off is off, whatever else is set (#7642).
    #expect(!NetworkSpeedReadout.shows(shown: false, always: true, controls: true))
    #expect(!NetworkSpeedReadout.shows(shown: false, always: false, controls: false))
    // Always Show on keeps the line on the bare picture, as before the choice existed.
    #expect(NetworkSpeedReadout.shows(shown: true, always: true, controls: false))
    // Always Show off: with the controls, and gone with them.
    #expect(NetworkSpeedReadout.shows(shown: true, always: false, controls: true))
    #expect(!NetworkSpeedReadout.shows(shown: true, always: false, controls: false))
    #expect(NetworkSpeedReadout.alwaysStandard)
}

/// The rate the wait compares against (#10912): the lowest of the recent samples, so one low sample from a stream
/// still opening lets go instead of holding "needs" under what arrives for the whole play.
@Test func requiredRateLetsGoOfOneLowSample() {
    var rate = RequiredRate()
    // The report: 14 KB/s sampled once while opening, then the real rate, 65 KB/s arriving.
    #expect(rate.update(14_000) == 14_000)
    for _ in 0..<9 { #expect(rate.update(400_000) == 14_000) }
    // The low sample has aged out of the window: what arrives (65 KB/s) is now under what is needed.
    #expect(rate.update(400_000) == 400_000)
    #expect(65_000 < rate.update(420_000)!)
    // Mid-segment samples run high; the settled boundary sample is the answer while it is recent.
    #expect(rate.update(900_000) == 400_000)
    // No sample this second, and samples that are not rates, leave the recent ones standing.
    #expect(rate.update(nil) == 400_000)
    #expect(rate.update(0) == 400_000)
    #expect(rate.update(.infinity) == 400_000)
    rate.reset()
    #expect(rate.update(nil) == nil)
}

/// A host worth naming on the wait screen (#10912): a bare hex identifier is not, a server's name is.
@Test func playbackServerNamesOnlyRecognisableHosts() {
    #expect(!PlaybackServer.isDisplayable("5d39f042748542028584c000e640c8ff"))
    #expect(!PlaybackServer.isDisplayable(nil))
    #expect(!PlaybackServer.isDisplayable(""))
    #expect(!PlaybackServer.isDisplayable("127.0.0.1"))
    #expect(!PlaybackServer.isDisplayable("localhost"))
    #expect(PlaybackServer.isDisplayable("cdn.example.com"))
    #expect(PlaybackServer.isDisplayable("5d39f042.example.com"))
    #expect(PlaybackServer.isDisplayable("192.168.1.10"))
    #expect(PlaybackServer.isDisplayable("nas"))
}

@Test func tvPlayerClockAlwaysShow() {
    #expect(TVPlayerClock.shows(always: false, controls: true))
    #expect(!TVPlayerClock.shows(always: false, controls: false))
    #expect(TVPlayerClock.shows(always: true, controls: false))
}

@Test func theClockShowsByItselfOnTheHour() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func at(_ hour: Int, _ minute: Int, _ second: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: hour, minute: minute, second: second))!
    }
    // Off unless chosen, even on the hour.
    #expect(!PlayerHourlyClock.shows(enabled: false, at: at(12, 0, 0), calendar: calendar))
    // The first minute of the hour, then gone again.
    #expect(PlayerHourlyClock.shows(enabled: true, at: at(12, 0, 0), calendar: calendar))
    #expect(PlayerHourlyClock.shows(enabled: true, at: at(13, 0, 59), calendar: calendar))
    #expect(!PlayerHourlyClock.shows(enabled: true, at: at(12, 1, 0), calendar: calendar))
    #expect(!PlayerHourlyClock.shows(enabled: true, at: at(12, 59, 59), calendar: calendar))
}


/// The clock's corner (#7942): top right unless the left was picked, and a damaged value stays right.
@Test func tvPlayerClockCorner() {
    #expect(TVPlayerClock.Corner(stored: nil) == .topRight)
    #expect(TVPlayerClock.Corner(stored: "topLeft") == .topLeft)
    #expect(TVPlayerClock.Corner(stored: "bottomLeft") == .topRight)
    #expect(TVPlayerClock.Corner.topRight.next == .topLeft)
    #expect(TVPlayerClock.Corner.topLeft.next == .topRight)
}
