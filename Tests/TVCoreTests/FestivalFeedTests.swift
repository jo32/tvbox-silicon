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
