import Foundation
import Testing
@testable import TVCore

private let build = MessageFeed.Build(platform: "ios", appStore: false, version: "1.8.60", number: 100)

private func feed(_ json: String) throws -> FestivalFeed {
    try JSONDecoder().decode(FestivalFeed.self, from: Data(json.utf8))
}

@Test func festivalIsOnBetweenStartAndEnd() throws {
    let decoded = try feed(#"{"festivals":[{"id":"x","style":"christmas","title":"Merry Christmas","start":"2026-12-20","end":"2026-12-27"}]}"#)
    #expect(decoded.current(for: build, at: MessageFeed.Message.date("2026-12-19T23:00:00Z")!) == nil)
    #expect(decoded.current(for: build, at: MessageFeed.Message.date("2026-12-24T12:00:00Z")!)?.style == .christmas)
    #expect(decoded.current(for: build, at: MessageFeed.Message.date("2026-12-27T00:00:00Z")!) == nil)
}

/// A holiday never runs on forever: one without an end isn't shown.
@Test func festivalWithoutEndNeverShows() throws {
    let decoded = try feed(#"{"festivals":[{"id":"x","style":"newYear","title":"Happy New Year","start":"2026-12-30"}]}"#)
    #expect(decoded.current(for: build, at: MessageFeed.Message.date("2027-01-01")!) == nil)
}

/// A style a later build added is skipped, and the rest of the feed still reads.
@Test func unknownFestivalStyleIsSkipped() throws {
    let decoded = try feed(#"""
    {"festivals":[{"id":"a","style":"lanternFestival","title":"A","start":"2026-01-01","end":"2030-01-01"},
                  {"id":"b","style":"newYear","title":"B","start":"2026-01-01","end":"2030-01-01"}]}
    """#)
    #expect(decoded.festivals.map(\.id) == ["b"])
    #expect(decoded.current(for: build, at: MessageFeed.Message.date("2027-01-01")!)?.id == "b")
}

@Test func festivalAimsLikeMessages() throws {
    let decoded = try feed(#"{"festivals":[{"id":"x","style":"christmas","title":"T","platforms":["tvos"],"start":"2026-01-01","end":"2030-01-01"}]}"#)
    let now = MessageFeed.Message.date("2027-01-01")!
    #expect(decoded.current(for: build, at: now) == nil)
    #expect(decoded.current(for: MessageFeed.Build(platform: "tvos", appStore: false, version: "1.8.60", number: 100), at: now) != nil)
}

@Test func subscriptionOffersFollowTheirChannels() {
    let offer = FestivalFeed.Offer(name: "Holiday", url: "https://example.com/sub.json", channels: ["direct"])
    #expect(offer.offered(to: build))
    #expect(!offer.offered(to: MessageFeed.Build(platform: "ios", appStore: true, version: "1.7.7", number: 100)))
}

@Test func pickOpensAsCatalogItem() {
    let pick = FestivalFeed.Pick(tmdb: 771, type: .movie, title: LocalizedText(["en": "Home Alone", "zh-Hans": "小鬼当家"]), year: 1990)
    let item = pick.catalogItem
    #expect(item.id == 771 && item.mediaType == .movie && item.year == 1990)
    #expect(item.originalName == "Home Alone")
}

@Test func liveChannelMatchesPlaylistNames() {
    let cctv1 = FestivalFeed.LiveChannel(name: "CCTV-1")
    #expect(cctv1.matches("CCTV-1 综合"))
    #expect(cctv1.matches("cctv1"))
    #expect(cctv1.matches("CCTV１HD"))
    #expect(!cctv1.matches("CCTV-13 新闻"))
    #expect(!cctv1.matches("CCTV"))
    let hunan = FestivalFeed.LiveChannel(name: "湖南卫视", aliases: ["湖南衛視"])
    #expect(hunan.matches("湖南卫视 HD"))
    #expect(hunan.matches("湖南衛視"))
    #expect(!hunan.matches("湖南都市"))
}

@Test func festivalTelegramInviteIsOptionalAndLocalized() throws {
    let decoded = try feed("""
    {"festivals":[
      {"id":"x","style":"christmas","title":"Christmas",
       "telegramInvite":{"title":{"en":"Join the group","zh-Hans":"加入群组"},"message":"A surprise awaits!","action":{"en":"Open gift","zh-Hans":"拆礼物"}}},
      {"id":"y","style":"newYear","title":"New Year"}
    ]}
    """)
    let invite = try #require(decoded.festivals.first?.telegramInvite)
    #expect(invite.title.text(language: "zh-Hans") == "加入群组")
    #expect(invite.message.text(language: "zh-Hans") == "A surprise awaits!")
    #expect(invite.action.text(language: "zh-Hans") == "拆礼物")
    #expect(decoded.festivals.count == 2)
    #expect(decoded.festivals.last?.telegramInvite == nil)
}

@Test func festivalReadsLiveChannelsAndSongs() throws {
    let decoded = try feed("""
    {"festivals": [{"id": "x", "style": "newYear", "title": {"en": "Hi"}, "end": "2030-01-01",
      "live": [{"name": "湖南卫视"}, {"name": "Gala", "url": "https://example.com/gala.m3u8"}],
      "music": [{"title": "Happy New Year", "artists": ["ABBA"]}]}]}
    """)
    let festival = try #require(decoded.festivals.first)
    #expect(festival.live?.map(\.name) == ["湖南卫视", "Gala"])
    #expect(festival.live?.last?.url?.host() == "example.com")
    let song = try #require(festival.music?.first)
    #expect(song.importSong.title == "Happy New Year" && song.importSong.artists == ["ABBA"])
}

@Test func festivalReadsHeroClips() throws {
    let decoded = try feed("""
    {"festivals": [{"id": "x", "style": "christmas", "title": {"en": "Hi"}, "end": "2030-01-01",
      "heroes": [{"id": "sled", "video": "https://example.com/sled.mp4", "portraitVideo": "https://example.com/sled-tall.mp4",
                  "title": {"en": "Merry Christmas"}},
                 {"id": "tree", "video": "https://example.com/tree.mp4"}]}]}
    """)
    let heroes = try #require(decoded.festivals.first?.heroes)
    #expect(heroes.map(\.id) == ["sled", "tree"])
    #expect(heroes[0].video(upright: true).lastPathComponent == "sled-tall.mp4")
    #expect(heroes[0].video(upright: false).lastPathComponent == "sled.mp4")
    // Without an upright clip a phone shows the wide one.
    #expect(heroes[1].video(upright: true).lastPathComponent == "tree.mp4")
    #expect(heroes[0].title?.text(language: "en") == "Merry Christmas" && heroes[1].title == nil)
}

@Test func festivalReadsItsOwnLook() throws {
    let decoded = try feed("""
    {"festivals": [{"id": "x", "style": "christmas", "title": {"en": "Hi"}, "end": "2030-01-01",
      "titleImage": {"url": {"en": "https://example.com/title-en.png", "zh-Hans": "https://example.com/title-hans.png"},
                     "width": 1200, "height": 400},
      "colors": {"accent": "#F2C35B", "background": "#07111fcc", "title": "red"},
      "scene": {"background": {"video": "https://example.com/bg.mp4", "webm": "https://example.com/bg.webm",
                                "poster": "https://example.com/bg.jpg", "width": 1920, "height": 1080},
                "overlay": {"video": "https://example.com/top.mov", "poster": "https://example.com/top.png", "width": 2560, "height": 640},
                "overlayPortrait": {"video": "https://example.com/top-tall.mov"},
                "overlayMac": {"poster": "https://example.com/top-mac.png"},
                "weather": "sparkles"}}]}
    """)
    let festival = try #require(decoded.festivals.first)
    let scene = try #require(festival.scene)
    // Without an upright background a phone shows the wide one; the overlay has its own.
    #expect(scene.background(upright: true)?.video?.lastPathComponent == "bg.mp4")
    #expect(scene.overlay(upright: true)?.video?.lastPathComponent == "top-tall.mov")
    #expect(scene.overlay(upright: false)?.aspect == 4)
    #expect(scene.overlayMac?.poster?.lastPathComponent == "top-mac.png")
    // A weather this build doesn't know doesn't lose the holiday; the app falls back to the style's.
    #expect(scene.weather == "sparkles")
    #expect(festival.titleImage?.address(language: "zh-Hans")?.lastPathComponent == "title-hans.png")
    #expect(festival.titleImage?.address(language: "ja")?.lastPathComponent == "title-en.png")
    #expect(festival.titleImage?.aspect == 3)
    let accent = try #require(FestivalFeed.Colors.rgba(festival.colors?.accent ?? ""))
    #expect(abs(accent.red - 242.0 / 255) < 0.001 && accent.alpha == 1)
    #expect(FestivalFeed.Colors.rgba("#07111fcc")?.alpha == 204.0 / 255)
    #expect(FestivalFeed.Colors.rgba("red") == nil && FestivalFeed.Colors.rgba("#12345") == nil && FestivalFeed.Colors.rgba("#+12345") == nil)
}

/// The published file: a mistake there would take every holiday away, so check what a test can.
@Test func websiteFestivalsAreValid() throws {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../website/public/festivals.json")
    let data = try Data(contentsOf: url)
    // Every entry must read in this build: the lenient decoder would hide a typo by skipping the holiday.
    let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let decoded = try JSONDecoder().decode(FestivalFeed.self, from: data)
    #expect((raw?["festivals"] as? [Any])?.count == decoded.festivals.count, "a holiday failed to decode")
    #expect(Set(decoded.festivals.map(\.id)).count == decoded.festivals.count, "holiday IDs must be unique")
    for festival in decoded.festivals {
        #expect(!festival.title.text(language: "en").isEmpty, "\(festival.id): no English title")
        #expect(Set(festival.platforms ?? []).isSubset(of: ["macos", "ios", "tvos"]), "\(festival.id): unknown platform")
        #expect(Set(festival.channels ?? []).isSubset(of: ["direct", "appstore"]), "\(festival.id): unknown channel")
        let start = festival.start.flatMap(MessageFeed.Message.date), end = festival.end.flatMap(MessageFeed.Message.date)
        #expect(start != nil && end != nil, "\(festival.id): start and end must be ISO 8601 dates")
        if let start, let end { #expect(start < end, "\(festival.id): ends before it starts") }
        for pick in festival.picks ?? [] {
            #expect(pick.tmdb > 0 && !pick.title.text(language: "en").isEmpty, "\(festival.id): pick \(pick.id) needs a TMDB ID and a title")
            #expect(pick.poster?.scheme == "https", "\(festival.id): pick \(pick.id) needs an https poster")
        }
        #expect(Set((festival.picks ?? []).map(\.id)).count == (festival.picks ?? []).count, "\(festival.id): a pick is listed twice")
        for channel in festival.live ?? [] {
            #expect(!FestivalFeed.LiveChannel.key(channel.name).isEmpty, "\(festival.id): a live channel needs a name")
            if let url = channel.url { #expect(url.scheme != nil, "\(festival.id): \(channel.name)'s url is not an address") }
        }
        for hero in festival.heroes ?? [] {
            #expect(hero.video.scheme == "https" && hero.portraitVideo.map { $0.scheme == "https" } != false,
                    "\(festival.id): clip \(hero.id) needs https videos")
        }
        #expect(Set((festival.heroes ?? []).map(\.id)).count == (festival.heroes ?? []).count, "\(festival.id): a clip is listed twice")
        let media = [festival.scene?.background, festival.scene?.backgroundPortrait, festival.scene?.overlay, festival.scene?.overlayPortrait, festival.scene?.overlayMac].compactMap { $0 }
        for item in media {
            #expect(item.video != nil || item.poster != nil, "\(festival.id): a scene clip needs a video or a poster")
            #expect([item.video, item.webm, item.poster].allSatisfy { $0.map { $0.scheme == "https" } != false }, "\(festival.id): scene files need https")
            #expect(item.video.map { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) } != false,
                    "\(festival.id): the app plays MP4 or MOV (HEVC with alpha for overlays), not \(item.video?.pathExtension ?? "")")
        }
        if let weather = festival.scene?.weather { #expect(["snow", "glitter", "embers", "none"].contains(weather), "\(festival.id): unknown weather") }
        for platform in festival.appTheme?.platforms ?? [] {
            #expect(FestivalFeed.AppTheme.platformNames.contains(platform), "\(festival.id): appTheme platform \(platform) is not ios, tvos or macos")
        }
        if let art = festival.titleImage {
            #expect(art.url.values["en"] != nil, "\(festival.id): the title image needs an English (default) picture")
            #expect(art.url.values.values.allSatisfy { URL(string: $0)?.scheme == "https" }, "\(festival.id): title images need https")
        }
        for color in festival.colors?.all ?? [] { #expect(FestivalFeed.Colors.rgba(color) != nil, "\(festival.id): \(color) is not #RRGGBB or #RRGGBBAA") }
        for song in festival.music ?? [] {
            #expect(!song.title.isEmpty && !song.artists.isEmpty, "\(festival.id): a song needs a title and an artist")
            if let cover = song.cover { #expect(cover.scheme == "https", "\(festival.id): \(song.title) needs an https cover") }
        }
        #expect(Set((festival.music ?? []).map(\.id)).count == (festival.music ?? []).count, "\(festival.id): a song is listed twice")
        for offer in festival.subscriptions ?? [] {
            #expect(URL(string: offer.url)?.scheme != nil, "\(festival.id): offer \(offer.url) is not an address")
        }
    }
}

@Test func festivalSaysWhereTheAppWearsItsLook() throws {
    let decoded = try feed("""
    {"festivals": [
      {"id": "a", "style": "christmas", "title": {"en": "Hi"}, "end": "2030-01-01",
       "appTheme": {"platforms": ["ios", "macos"], "ornaments": false, "snowfall": false}},
      {"id": "b", "style": "newYear", "title": {"en": "Hi"}, "end": "2030-01-01", "appTheme": {"platforms": []}},
      {"id": "c", "style": "springFestival", "title": {"en": "Hi"}, "end": "2030-01-01", "appTheme": {}}]}
    """)
    let looks = decoded.festivals.map(\.appTheme)
    #expect(looks[0]?.worn(on: "macos") == true && looks[0]?.worn(on: "tvos") == false)
    #expect(looks[0]?.ornaments == false && looks[0]?.snowfall == false)
    // An empty list is nowhere; no list leaves it to the app (everywhere but the Mac).
    #expect(looks[1]?.worn(on: "ios") == false)
    #expect(looks[2]?.worn(on: "ios") == nil && looks[2]?.ornaments == nil)
}

@Test func webTabsReadLeniently() throws {
    let decoded = try feed(#"""
    {"festivals":[],"tabs":[{"id":"review","title":{"en":"Year in Review","zh-Hans":"年度回顾"},"url":"https://yingxia.getmegaportal.com/review","place":"last","identity":true},
                            {"id":"no-address","title":"Broken"},
                            {"id":"plain","title":"Plain","url":"http://yingxia.getmegaportal.com/x"},
                            {"id":"script","title":"Script","url":"javascript:alert(1)"},
                            {"id":"over","title":"Over","url":"https://yingxia.getmegaportal.com/over","end":"2026-01-01"}]}
    """#)
    let now = MessageFeed.Message.date("2026-12-30")!
    #expect(decoded.tabs(for: build, at: now).map(\.id) == ["review"])
    #expect(decoded.tabs(for: build, at: now).first?.title.text(language: "zh-Hans") == "年度回顾")
    // Feeds without tabs, or with something else there, keep their holidays.
    #expect(try feed(#"{"festivals":[]}"#).tabs.isEmpty)
    #expect(try feed(#"{"festivals":[{"id":"x","style":"christmas","title":"T"}],"tabs":"soon"}"#).festivals.count == 1)
    // The saved copy reads back the same.
    #expect(try JSONDecoder().decode(FestivalFeed.self, from: JSONEncoder().encode(decoded)) == decoded)
}

/// The viewer's year is the app's own page: it needs no address. A page this build doesn't know falls back to one.
@Test func yearInReviewTab() throws {
    let decoded = try feed(#"""
    {"festivals":[],"tabs":[{"id":"year","title":"Year","page":"yearInReview","start":"2026-12-26","end":"2027-01-15"},
                            {"id":"later","title":"Later","page":"somethingNew"},
                            {"id":"both","title":"Both","page":"somethingNew","url":"https://yingxia.getmegaportal.com/x"}]}
    """#)
    let on = decoded.tabs(for: build, at: MessageFeed.Message.date("2026-12-30")!)
    #expect(on.map(\.id) == ["year", "both"])
    #expect(on.map(\.isYearInReview) == [true, false])
    #expect(decoded.tabs(for: build, at: MessageFeed.Message.date("2027-02-01")!).map(\.id) == ["both"])
}

@Test func atMostThreeWebTabs() throws {
    let tabs = (1...5).map { #"{"id":"\#($0)","title":"T","url":"https://yingxia.getmegaportal.com/\#($0)"}"# }.joined(separator: ",")
    #expect(try feed(#"{"festivals":[],"tabs":[\#(tabs)]}"#).tabs(for: build).map(\.id) == ["1", "2", "3"])
}

/// Who is signed in is only ever told to this website, over https, for a tab the feed marks.
@Test func onlyThisWebsiteMayAskWho() throws {
    func tab(_ url: String, identity: Bool = true) throws -> FestivalFeed.WebTab {
        try #require(try feed(#"{"festivals":[],"tabs":[{"id":"t","title":"T","url":"\#(url)","identity":\#(identity)}]}"#).tabs.first)
    }
    let own = try tab("https://yingxia.getmegaportal.com/review")
    #expect(own.mayAskWho(scheme: "https", host: "yingxia.getmegaportal.com", port: 0))
    #expect(!own.mayAskWho(scheme: "http", host: "yingxia.getmegaportal.com", port: 0))
    #expect(!own.mayAskWho(scheme: "https", host: "yingxia.getmegaportal.com", port: 8443))
    #expect(!own.mayAskWho(scheme: "https", host: "example.com", port: 0))
    #expect(!own.mayAskWho(scheme: "https", host: "yingxia.getmegaportal.com.example.com", port: 0))
    #expect(!(try tab("https://yingxia.getmegaportal.com/review", identity: false)).mayAskWho(scheme: "https", host: "yingxia.getmegaportal.com", port: 0))
    #expect(!(try tab("https://example.com/x")).mayAskWho(scheme: "https", host: "example.com", port: 0))
    // A test server counts only where the app asks for it (debug builds reading a test feed).
    let local = try tab("http://127.0.0.1:8080/x")
    #expect(!local.mayAskWho(scheme: "http", host: "127.0.0.1", port: 8080))
    #expect(local.mayAskWho(scheme: "http", host: "127.0.0.1", port: 8080, local: true))
    // One on the network may be shown, never told who is signed in.
    let nearby = try tab("http://192.168.1.20:8080/x")
    #expect(nearby.address() == nil && nearby.address(local: true) != nil)
    #expect(!nearby.mayAskWho(scheme: "http", host: "192.168.1.20", port: 8080, local: true))
    for outside in ["http://8.8.8.8/x", "http://172.32.0.1/x", "http://10.example.com/x", "http://192.168.1.example.com/x"] {
        #expect(try tab(outside).address(local: true) == nil)
    }
}
