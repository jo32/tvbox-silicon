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
