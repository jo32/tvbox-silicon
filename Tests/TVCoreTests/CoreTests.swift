import Foundation
import Testing
@testable import TVCore

private let base = URL(string: "https://example.com/config/main.json")!
private func fixture(_ name: String, _ ext: String) throws -> Data {
    try Data(contentsOf: #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")))
}
@Test func realFantaiyingSubscription() throws {
    let config = try Subscription.parse(fixture("fantaiying", "json"), origin: URL(string: "https://raw.githubusercontent.com/qist/tvbox/master/fty.json")!)
    #expect(config.sites.count == 47)
    #expect(config.lives.count == 6)
    #expect(config.sites.allSatisfy { $0.type == 3 })
    #expect(config.sites.filter(\.native).isEmpty)
    #expect(config.spiderURL?.absoluteString == "https://raw.githubusercontent.com/qist/tvbox/master/jar/fan.txt")
    #expect(config.lives[1].headers["User-Agent"] == "bingcha/1.1 (mianfeifenxiang)")
    #expect(config.sites.first(where: { $0.key == "立播" })?.raw["ext"]?.object?["siteUrl"]?.string == "https://www.libvio.pw/")
}
@Test func persistedSubscriptionKeepsOriginAndOpaqueFields() throws {
    let config = try Subscription.parse(fixture("fantaiying", "json"), origin: base)
    let saved = try JSONEncoder().encode(config)
    let restored = try JSONDecoder().decode(Subscription.self, from: saved)
    #expect(restored.raw == config.raw)
    #expect(restored.origin == config.origin)
    #expect(restored.sites == config.sites)
}
@Test func flexibleTypesAndRelativeURLs() throws {
    let data = Data(#"{"sites":[{"key":"a","api":"./vod","type":"4"},{"key":"a","api":"duplicate","type":4}],"lives":[{"name":"Live","url":"../live.m3u"}]}"#.utf8)
    let config = try Subscription.parse(data, origin: base)
    #expect(config.sites.count == 1)
    #expect(config.sites[0].native)
    #expect(config.lives[0].url.absoluteString == "https://example.com/live.m3u")
}
@Test func invalidConfigurationsAndSchemesFail() throws {
    #expect(throws: (any Error).self) { try Subscription.parse(Data("{}".utf8), origin: base) }
    for value in ["", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/a", "not a url"] {
        #expect(throws: (any Error).self) { try WebAddress.resolve(value) }
    }
}
@Test func typedAddressesForgiveMissingSchemeAndFullWidthPunctuation() throws {
    #expect(try WebAddress.resolve(typed: "example.com/config.json").absoluteString == "http://example.com/config.json")
    #expect(try WebAddress.resolve(typed: " 192.168.1.5:8080/a?x=1 \n").absoluteString == "http://192.168.1.5:8080/a?x=1")
    #expect(try WebAddress.resolve(typed: "https：／／example.com／a.json").absoluteString == "https://example.com/a.json")
    #expect(try WebAddress.resolve(typed: "https://example.com/a").absoluteString == "https://example.com/a")
    for value in ["", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/a", "not a url", "example", "example.com /a"] {
        #expect(throws: (any Error).self) { try WebAddress.resolve(typed: value) }
    }
}
@Test func serverAddressesWithPort443SpeakTLS() throws {
    // #3618: a domain with port 443, typed with or without a scheme.
    #expect(try WebAddress.server(typed: "media.example.com:443").absoluteString == "https://media.example.com")
    #expect(try WebAddress.server(typed: "https://media.example.com:443/emby").absoluteString == "https://media.example.com/emby")
    #expect(try WebAddress.server(typed: "http://media.example.com:443").absoluteString == "https://media.example.com")
    #expect(try WebAddress.server(typed: "https://media.example.com:8920").absoluteString == "https://media.example.com:8920")
    #expect(try WebAddress.server(typed: "http://nas:80/dav").absoluteString == "http://nas/dav")
    #expect(try WebAddress.server(typed: "nas:8096").absoluteString == "http://nas:8096")
    #expect(try WebAddress.server(typed: " 192.168.1.10:5244 ").absoluteString == "http://192.168.1.10:5244")
    #expect(try WebAddress.server(typed: "dav.example.com/dav/").absoluteString == "http://dav.example.com/dav/")
    #expect(try WebAddress.server(typed: "https://u:p@nas.example.com/x").absoluteString == "https://u:p@nas.example.com/x")
    for value in ["", "ftp://example.com", "not a url"] {
        #expect(throws: (any Error).self) { try WebAddress.server(typed: value) }
    }
}
@Test func m3uGroupsHeadersAndCommas() throws {
    let text = """
    #EXTM3U
    #EXTINF:-1 tvg-logo="../logo.png" group-title="News, Live",News One
    #EXTVLCOPT:http-user-agent=CustomPlayer
    #EXTVLCOPT:http-referrer=https://example.com/
    ../stream/news.m3u8
    #EXTINF:-1 group-title="Sports",Sports Two
    https://media.example.com/live.m3u8|User-Agent=TV%20App
    #EXTINF:-1,Invalid
    rtmp://example.com/live
    """
    let channels = try Playlist.parse(text, origin: base, headers: ["User-Agent": "Default"])
    #expect(channels.count == 2)
    #expect(channels[0].group == "News, Live")
    #expect(channels[0].name == "News One")
    #expect(channels[0].logo?.absoluteString == "https://example.com/logo.png")
    #expect(channels[0].headers["Referer"] == "https://example.com/")
    #expect(channels[1].headers["User-Agent"] == "TV App")
    #expect(channels[1].headers["Referer"] == nil)
}
/// #995: "我的电视" (APTV-style) sets `http-user-agent` on the #EXTINF line; its CCTV1 server answers 404 to any other agent.
@Test func m3uHeadersOnTheEntryLine() throws {
    let text = """
    #EXTM3U x-tvg-url="http://example.com/e.xml"
    #EXTINF:-1 tvg-name="CCTV1" http-user-agent="AptvPlayer-UA" group-title="央视频道",CCTV1
    http://example.com/live.php?id=CCTV1
    #EXTINF:-1 http-referrer="https://example.com/" group-title="News",News
    https://example.com/news.m3u8
    #EXTINF:-1 http-user-agent="Entry" group-title="News",Overridden
    #EXTVLCOPT:http-user-agent=Option
    https://example.com/other.m3u8
    #EXTINF:-1 group-title="News",Plain
    https://example.com/plain.m3u8
    """
    let channels = try Playlist.parse(text, origin: base, headers: ["User-Agent": "Default"])
    #expect(channels.map(\.headers["User-Agent"]) == ["AptvPlayer-UA", "Default", "Option", "Default"])
    #expect(channels.map(\.headers["Referer"]) == [nil, "https://example.com/", nil, nil])
    #expect(channels[0].group == "央视频道")
}
/// #6614: a list can name one agent for the whole list on its `#EXTM3U` header; entries naming their own keep it.
@Test func m3uHeaderAgentAppliesToEveryEntry() throws {
    let text = """
    #EXTM3U http-user-agent="ListAgent" http-referrer="https://list.example/"
    #EXTINF:-1,Plain
    https://example.com/plain.m3u8
    #EXTINF:-1 http-user-agent="EntryAgent",Own
    https://example.com/own.m3u8
    #EXTINF:-1,Option
    #EXTVLCOPT:http-user-agent=OptionAgent
    https://example.com/option.m3u8
    """
    let channels = try Playlist.parse(text, origin: base, headers: ["User-Agent": "Default"])
    #expect(channels.map(\.headers["User-Agent"]) == ["ListAgent", "EntryAgent", "OptionAgent"])
    #expect(channels.map(\.headers["Referer"]) == ["https://list.example/", "https://list.example/", "https://list.example/"])
}
@Test func m3uAttributeParsingEdgeCases() throws {
    let text = """
    #EXTM3U url-tvg="https://fallback.example/a.xml" x-tvg-url="https://primary.example/b.xml"
    #EXTINF:-1 tvg-id="  " tvg-name="CCTV1"tvg-logo="https://img.example/logo.png?w=200&h=100" group-title="News, Sports" http-referer="https://ref1.example/" http-referrer="https://ref2.example/" group-title="Ignored",Channel, One
    https://example.com/1.m3u8
    #EXTINF:-1 foo="bar"catchup-source="/{utc}" tvg-id="id-2" tvg-name="Fallback"
    https://example.com/2.m3u8
    """
    #expect(Playlist.guideAddress(in: text) == "https://primary.example/b.xml")
    let channels = try Playlist.parse(text, origin: base)
    #expect(channels.count == 2)
    #expect(channels[0].name == "Channel, One")
    #expect(channels[0].group == "News, Sports")
    #expect(channels[0].guideID == "CCTV1")
    #expect(channels[0].logo?.absoluteString == "https://img.example/logo.png?w=200&h=100")
    #expect(channels[0].headers["Referer"] == "https://ref2.example/")
    #expect(channels[1].name == L10n.text("Unnamed channel"))
    #expect(channels[1].guideID == "id-2")
    #expect(channels[1].catchup == nil)
}
@Test func txtGroupsAndDeduplication() throws {
    let text = "新闻,#genre#\n一台,https://example.com/1.m3u8\n一台,https://example.com/1.m3u8\n体育,#genre#\n二台,https://example.com/2.m3u8"
    let channels = try Playlist.parse(text, origin: base)
    #expect(channels.count == 2)
    #expect(channels[0].group == "新闻")
    #expect(channels[1].group == "体育")
    #expect(throws: (any Error).self) { try Playlist.parse("<html>502 Bad Gateway</html>", origin: base) }
}
/// #679: a channel listed again in its group, or with TVBox's `url1#url2`, is one channel with several lines.
@Test func repeatedChannelsBecomeLinesOfOne() throws {
    let text = """
    央视,#genre#
    CCTV1,https://a.example.com/1.m3u8
    CCTV1,https://b.example.com/1.m3u8$备用|Referer=https://b.example.com/
    CCTV2,https://a.example.com/2.m3u8#https://b.example.com/2.m3u8$高清#https://a.example.com/2.m3u8
    CCTV1,https://a.example.com/1.m3u8
    卫视,#genre#
    CCTV1,https://c.example.com/1.m3u8
    Fragment,https://a.example.com/live.m3u8#t=1
    """
    let channels = try Playlist.parse(text, origin: base, headers: ["User-Agent": "Default"])
    #expect(channels.map(\.name) == ["CCTV1", "CCTV2", "CCTV1", "Fragment"])
    #expect(channels[0].alternates == [ChannelLine(url: URL(string: "https://b.example.com/1.m3u8")!,
                                                   headers: ["User-Agent": "Default", "Referer": "https://b.example.com/"])])
    #expect(channels[0].headers == ["User-Agent": "Default"])
    #expect(channels[0].lines.map(\.url.host) == ["a.example.com", "b.example.com"])
    #expect(channels[1].lines.map(\.url.absoluteString) == ["https://a.example.com/2.m3u8", "https://b.example.com/2.m3u8"])
    #expect(channels[2].group == "卫视" && channels[2].alternates.isEmpty)
    #expect(channels[3].url.absoluteString == "https://a.example.com/live.m3u8#t=1")
    // M3U too, by name within the group.
    let m3u = try Playlist.parse("""
    #EXTM3U
    #EXTINF:-1 group-title="News",News
    https://a.example.com/news.m3u8
    #EXTINF:-1 group-title="News" http-user-agent="Other",News
    https://b.example.com/news.m3u8
    """, origin: base)
    #expect(m3u.count == 1 && m3u[0].alternates.map(\.headers["User-Agent"]) == ["Other"])
}

/// #802: an XMLTV guide (gzipped, as most are) keeps the playlist's channels' programmes in time, matched by tvg-id or
/// by name however the two spell it.
@Test func programGuideReadsXMLTV() throws {
    let gz = try #require(Data(base64Encoded: "H4sIAAAAAAAC/62SzU7CQBSF9z7FZBZuTG2nGAOxLQsSnwDdT2CkTcq0aUeC7lho3JCgElDjyqBo0ISFMRJMfBla6Vs4lJ8ACinR2dxkzs35zr0zSrKYN0GBOK5hURWiTQkCQjNW1qA5Fe6ld4U4TGprCiuAHKHEwcxyBIMeWALFeaJCRlwGuZ7RMaXEBEaWm0BNyRqubeKjsAuYeGB2rEMtlUrvI0WcVmd7ww4Bga/uh1c5m+8UR5g5oH5IMV0M9Ts1r1z3yq1+8zSio8V04sw5at7JW69bC+7Og9LlEh/bsXIOzvMILsMOU6EsydsIoZgUl/gBG4MKuWjZU1piWhuZDVfJDGbOjHP16DWeFDG85+QJbwl7CyUWsrkWi8yutYN6t1+q+hcvkwRZ4ma0It/IoEbNE1+WR1otD1jHeXsH8K347eqfFjOBjb/U0Mv7bPU6Fa/R9G+f+5X7FREyWjyrLEfA+9c3Qf11OOs/vnuI/ske//0hp/de7j+UfqeKrKCtfQMHVp2BQgQAAA=="))
    let cctv = { var c = Channel(name: "CCTV-1 高清", group: "央视", url: URL(string: "https://example.com/1")!); c.guideID = "1"; return c }()
    let hunan = Channel(name: "湖南卫视HD", group: "卫视", url: URL(string: "https://example.com/2")!)
    let from = Date(timeIntervalSince1970: 1_794_652_200) // 2026-11-14 18:30 +0800
    let guide = try ProgramGuide.xmltv(gz, wanted: ProgramGuide.wanted([cctv, hunan]), from: from, to: from.addingTimeInterval(30 * 3600))
    let news = try #require(guide.schedule(for: cctv))
    #expect(news.map(\.title) == ["新闻 & 天气", "新闻联播"])
    #expect(news.now(at: from.addingTimeInterval(45 * 60))?.title == "新闻联播")
    #expect(news.next(after: from)?.title == "新闻联播")
    let shows = try #require(guide.schedule(for: hunan))
    // A programme without a stop time runs until the next one.
    #expect(shows.first?.end == ProgramGuide.xmltvDate("20261114210000 +0800"))
    #expect(shows.now(at: from.addingTimeInterval(2 * 3600))?.title == "快乐大本营")
    #expect(guide.schedule(for: Channel(name: "其他频道", url: URL(string: "https://example.com/3")!)) == nil)
    #expect(ProgramGuide.xmltvDate("20261114190000 +0800") == Date(timeIntervalSince1970: 1_794_654_000))
    #expect(ProgramGuide.xmltvDate("20261114110000") == Date(timeIntervalSince1970: 1_794_654_000))
    // The other offset spellings guides write mean the same instant, not UTC.
    #expect(ProgramGuide.xmltvDate("20261114190000 +08:00") == Date(timeIntervalSince1970: 1_794_654_000))
    #expect(ProgramGuide.xmltvDate("20261114190000 +08") == Date(timeIntervalSince1970: 1_794_654_000))
    #expect(ProgramGuide.xmltvDate("20261114190000+08:00") == Date(timeIntervalSince1970: 1_794_654_000))
    #expect(ProgramGuide.xmltvDate("20261114053000 -05:30") == Date(timeIntervalSince1970: 1_794_654_000))
}

@Test func programGuideKeysMatchHowPlaylistsSpellChannels() {
    #expect(ProgramGuide.key("CCTV-1 综合") == "cctv1")
    #expect(ProgramGuide.key("ＣＣＴＶ１高清") == "cctv1")
    #expect(ProgramGuide.key("CCTV5+ 体育赛事") == "cctv5+")
    #expect(ProgramGuide.key("CCTV-4K") == "cctv4k")
    #expect(ProgramGuide.key("湖南卫视HD") == ProgramGuide.key("湖南卫视"))
    #expect(ProgramGuide.key("翡翠台 高清") == "翡翠台")
}

/// #802: where a playlist's guide comes from, and a DIYP answer for one channel's day.
@Test func programGuideAddressesAndDIYP() throws {
    let text = "#EXTM3U x-tvg-url=\"https://epg.example/e.xml.gz, https://other.example/b.xml\"\n#EXTINF:-1 tvg-id=\"cctv1\" tvg-name=\"CCTV1\",CCTV-1\nhttps://example.com/1.m3u8\n#EXTINF:-1 tvg-name=\"湖南卫视\",湖南卫视 HD\nhttps://example.com/2.m3u8\n"
    #expect(Playlist.guideAddress(in: text) == "https://epg.example/e.xml.gz, https://other.example/b.xml")
    #expect(GuideAddress.list(try #require(Playlist.guideAddress(in: text)))
            == [.xmltv(URL(string: "https://epg.example/e.xml.gz")!), .xmltv(URL(string: "https://other.example/b.xml")!)])
    #expect(Playlist.guideAddress(in: "频道,#genre#\nCCTV1,https://example.com/1") == nil)
    let channels = try Playlist.parse(text, origin: URL(string: "https://example.com/list.m3u")!)
    #expect(channels.map(\.guideID) == ["cctv1", "湖南卫视"])
    let data = Data(#"{"lives":[{"name":"直播","url":"https://example.com/list.m3u","epg":"https://diyp.example/?ch={name}&date={date}"}]}"#.utf8)
    let subscription = try Subscription.parse(data, origin: URL(string: "https://example.com/c.json")!)
    let source = try #require(subscription.lives.first)
    let epg = try #require(source.guide)
    let address = try #require(GuideAddress(epg))
    let day = Date(timeIntervalSince1970: 1_794_652_200) // 2026-11-14 18:30 +0800
    #expect(address.address(for: "CCTV-1 综合", on: day)?.absoluteString
            == "https://diyp.example/?ch=CCTV-1%20%E7%BB%BC%E5%90%88&date=2026-11-14")
    #expect(GuideAddress("e.xml.gz", relativeTo: URL(string: "https://epg.example/list/")) == .xmltv(URL(string: "https://epg.example/list/e.xml.gz")!))
    #expect(GuideAddress("") == nil)
    let answer = Data(#"{"channel_name":"CCTV1","date":"2026-11-14","epg_data":[{"start":"23:30","end":"00:30","title":"午夜剧场"},{"start":"19:00","end":"19:30","title":"新闻联播"},{"start":"19:30","end":"","title":"焦点访谈"}]}"#.utf8)
    let day1 = ProgramGuide.diyp(answer, on: day)
    #expect(day1.map(\.title) == ["新闻联播", "焦点访谈", "午夜剧场"])
    #expect(day1[0].start == Date(timeIntervalSince1970: 1_794_654_000))
    #expect(day1[1].end == day1[2].start)
    #expect(day1[2].end == Date(timeIntervalSince1970: 1_794_673_800)) // 00:30 the next day
    #expect(day1.now(at: day.addingTimeInterval(45 * 60))?.title == "新闻联播")
}

/// #1010: Previous and Next Channel go round the list the channel was picked from.
@Test func liveLineupGoesRoundItsChannels() {
    let channels = ["一", "二", "三"].map { Channel(name: $0, group: "G", url: URL(string: "https://example.com/\($0.unicodeScalars.first!.value)")!) }
    let lineup = LiveLineup(title: "List", channels: channels)
    #expect(lineup.neighbor(of: channels[0], back: false)?.name == "二")
    #expect(lineup.neighbor(of: channels[0], back: true)?.name == "三")
    #expect(lineup.neighbor(of: channels[2], back: false)?.name == "一")
    #expect(lineup.position(of: channels[1]) == 1)
    let stranger = Channel(name: "四", group: "G", url: URL(string: "https://example.com/4")!)
    #expect(lineup.position(of: stranger) == nil && lineup.neighbor(of: stranger, back: false) == nil)
    #expect(LiveLineup(title: "One", channels: [channels[0]]).neighbor(of: channels[0], back: false) == nil)
}

/// #1172: a channel found by search switches through the playlist it came from.
@Test func liveLineupFindsThePlaylistHoldingAChannel() {
    let make = { (name: String, n: Int) in Channel(name: name, group: "G", url: URL(string: "https://example.com/\(n)")!) }
    let first = [make("一", 1), make("二", 2)], second = [make("三", 3), make("四", 4), make("五", 5)]
    let lists = [(title: "A", channels: first), (title: "B", channels: second)]
    let lineup = LiveLineup.first(holding: second[1], in: lists)
    #expect(lineup?.title == "B" && lineup?.channels.count == 3 && lineup?.position(of: second[1]) == 1)
    #expect(LiveLineup.first(holding: make("六", 6), in: lists) == nil)
}

/// A favorite saved before channels had lines still opens, and one with lines keeps them.
@Test func channelLinesAreSavedAndOptional() throws {
    let old = #"{"name":"CCTV1","group":"央视","url":"https://a.example.com/1.m3u8","headers":{}}"#
    let decoded = try JSONDecoder().decode(Channel.self, from: Data(old.utf8))
    #expect(decoded.alternates.isEmpty && decoded.lines.count == 1)
    var channel = Channel(name: "CCTV1", group: "央视", url: URL(string: "https://a.example.com/1.m3u8")!)
    channel.alternates = [ChannelLine(url: URL(string: "https://b.example.com/1.m3u8")!, headers: ["Referer": "x"])]
    let again = try JSONDecoder().decode(Channel.self, from: JSONEncoder().encode(channel))
    #expect(again == channel && again.lines[1].headers == ["Referer": "x"] && again.lines[1].name == "CCTV1")
}

@Test func apiQueryPreservesExistingAuthentication() throws {
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","api":"https://example.com/api?token=abc&pg=99","type":4,"ext":{"foo":"中文"}}]}"#.utf8), origin: base)
    let client = CatalogClient(site: config.sites[0], origin: base)
    let url = try client.requestURL(["pg": "2", "wd": "a&b + 中文"])
    let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(items.filter { $0.name == "pg" }.count == 1)
    #expect(items.first { $0.name == "token" }?.value == "abc")
    #expect(items.first { $0.name == "wd" }?.value == "a&b + 中文")
    let ext = try #require(items.first { $0.name == "extend" }?.value)
    #expect(try JSONDecoder().decode([String: String].self, from: Data(ext.utf8)) == ["foo": "中文"])
}
@Test func pluginCannotAccidentallyBeCalledAsHTTP() throws {
    let config = try Subscription.parse(fixture("fantaiying", "json"), origin: base)
    #expect(throws: (any Error).self) { try CatalogClient(site: config.sites[0], origin: base).requestURL([:]) }
}
@Test func episodeFlagsAndNumericVideoIDs() throws {
    let json = try JSONDecoder().decode([String: JSONValue].self, from: Data(#"{"vod_id":123,"vod_name":"Film","vod_play_from":"A$$$B","vod_play_url":"E1$https://e.com/1.m3u8#E2$https://e.com/2.m3u8$$$Main$opaque-id","vod_content":"<p>Hello</p>"}"#.utf8))
    let video = try #require(Video(json: json, origin: base))
    #expect(video.id == "123")
    #expect(video.episodes.count == 3)
    #expect(video.episodes[2].flag == "B")
    #expect(video.episodes[2].address == "opaque-id")
    #expect(video.synopsis == "Hello")
}
@Test func driveFoldersOpenAsListings() throws {
    // csp_AList (小雅 drives) lists folders and files with vod_tag "folder" / "file".
    let folder = try #require(Video(json: ["vod_id": .string("小雅/电影/2024"), "vod_name": .string("2024"), "vod_tag": .string("folder")], origin: base))
    let file = try #require(Video(json: ["vod_id": .string("小雅/电影/a.mkv"), "vod_name": .string("a.mkv"), "vod_tag": .string("file")], origin: base))
    let film = try #require(Video(json: ["vod_id": .string("1"), "type_name": .string("剧情"), "vod_class": .string("动作")], origin: base))
    #expect(folder.isFolder)
    #expect(!file.isFolder)
    #expect(!film.isFolder)
}
@Test func synopsisDecodesDoubleEscapedEntities() {
    #expect(HTMLText.plain("该剧改编。 &amp;nbsp; &amp;nbsp;&amp;nbsp") == "该剧改编。")
    #expect(HTMLText.plain("<p>Tom &amp;amp; Jerry&#39;s &ldquo;day&rdquo;</p><br/>Part&#x20;2") == "Tom & Jerry's “day”\nPart 2")
    #expect(HTMLText.plain("R&D &unknown; a&b") == "R&D &unknown; a&b")
}
@Test func synopsisDropsOnlyLayoutLabelLines() {
    // A line that holds only a 线路 label or a quality word is page layout, not plot.
    #expect(HTMLText.synopsis("<p>一段正经剧情。</p><br>播放线路1<br>高清线路二<br>蓝光<br>1080P<br>线路：") == "一段正经剧情。")
    #expect(HTMLText.synopsis("4K") == "")
    // The provider's own text stays, its promotion and addresses included.
    #expect(HTMLText.synopsis("《xxx》讲述了……<br>最新网址 http://abc.com<br>线路1<br>永久域名 www.xyz.net")
            == "《xxx》讲述了……\n最新网址 http://abc.com\n永久域名 www.xyz.net")
    for plot in ["他按照信上的地址找到了失散多年的妹妹。", "一名弹幕网站的UP主卷入风波。", "线路是他唯一的退路",
                 "Adam.Smith.Jr returns to Boston.\nA 1080p remaster of the 1999 film.", "主角历经磨难，最终成长。"] {
        #expect(HTMLText.synopsis(plot) == plot)
    }
    // A plugin's config center address must survive: ConfigCenter reads it from the synopsis (#360).
    #expect(HTMLText.synopsis("请打开网页版配置中心：http://192.168.1.5:19988/config") == "请打开网页版配置中心：http://192.168.1.5:19988/config")
    #expect(HTMLText.synopsis("手机扫码打开：http://127.0.0.1:52380/website") == "手机扫码打开：http://127.0.0.1:52380/website")
}

@Test func namesDecodeEntitiesWithoutStrippingText() {
    #expect(HTMLText.name("宝可梦 太阳&amp;月亮 第三季") == "宝可梦 太阳&月亮 第三季")
    #expect(HTMLText.name("I &lt;3 &amp;amp; you") == "I <3 & you")
    #expect(HTMLText.name("  A\u{3000}\u{3000}B ") == "A B")
    let video = Video(json: ["vod_id": .string("1"), "vod_name": .string("Tom &amp; Jerry"), "vod_play_url": .string("第1集 &amp; 序$https://e.com/1.m3u8")],
                      origin: URL(string: "https://e.com")!)
    #expect(video?.name == "Tom & Jerry")
    #expect(video?.episodes.first?.name == "第1集 & 序")
}
@Test func dexJarActuallyExecutesBytecode() async throws {
    let runtime = JarRuntime()
    let jar = try fixture("runtime-probe", "jar")
    let report = await runtime.inspect(jar)
    #expect(report.status == 0)
    #expect(report.dexFiles == 1)
    #expect(report.classes == 1)
    let run = await runtime.runStaticInt(jar, className: "Ltvbox/RuntimeProbe;", method: "run")
    #expect(run.status == 0, "\(run.message)")
    #expect(run.value == 42)
    #expect(run.instructions > 10)
}
@Test func interpreterStopsInfiniteLoop() async throws {
    let result = await JarRuntime().runStaticInt(try fixture("runtime-probe", "jar"), className: "Ltvbox/RuntimeProbe;", method: "forever")
    #expect(result.status != 0)
    #expect(result.message.contains("BUDGET") || result.message.contains("CANCELLED"))
}
@Test func malformedJarFailsWithoutExecution() async {
    let report = await JarRuntime().inspect(Data("not a jar".utf8))
    #expect(report.status != 0)
    #expect(report.instructions == 0)
}
@Test func nativeLibrariesAreRejectedBeforeCodeRuns() async throws {
    let result = await JarRuntime().runStaticInt(try fixture("native-probe", "jar"), className: "Ltvbox/RuntimeProbe;", method: "run")
    #expect(result.nativeLibraries == 1)
    #expect(result.status == 1001)
    #expect(result.instructions == 0)
}

/// `vod_duration` (#7409): minutes, clock time and words all read as minutes; anything else is nil.
@Test func videoDurationReadsAsMinutes() {
    #expect(Video.durationMinutes("102") == 102)
    #expect(Video.durationMinutes("1:42:10") == 102)
    #expect(Video.durationMinutes("42:10") == 42)
    #expect(Video.durationMinutes("102分钟") == 102)
    #expect(Video.durationMinutes("1小时42分") == 102)
    #expect(Video.durationMinutes("1小時42分鐘") == 102)
    #expect(Video.durationMinutes("1时42分") == 102)
    #expect(Video.durationMinutes("1H42M") == 102)
    #expect(Video.durationMinutes("6120") == nil)
    #expect(Video.durationMinutes("9223372036854775807:1:1") == nil)
    #expect(Video.durationMinutes("") == nil)
    #expect(Video.durationMinutes("HD") == nil)
    #expect(Video.durationMinutes("0") == nil)
}

/// The file size a copy names (#5707), for sorting copies largest first.
@Test func copySizeReadsFromTitle() {
    #expect(VideoQualityHint.sizeBytes("S01E01 [4.20GB]") == Int64(4.20 * 1_073_741_824))
    #expect(VideoQualityHint.sizeBytes("850MB") == Int64(850 * 1_048_576))
    #expect(VideoQualityHint.sizeBytes("1080P") == nil)
    #expect(VideoQualityHint.largestFirst(["a", "b 900MB", "c", "d 1.5GB"], text: { $0 }) == ["d 1.5GB", "b 900MB", "a", "c"])
    #expect(VideoQualityHint.sizeBytes("") == nil)
}

/// #5707: copies by the bitrate their words name; those that name none keep the largest file first.
@Test func copiesSortByTheBitrateTheyName() {
    #expect(VideoQualityHint.bitrate("4K 25Mbps") == 25_000_000)
    #expect(VideoQualityHint.bitrate("1080P 码率：8.5M") == 8_500_000)
    #expect(VideoQualityHint.bitrate("1080P 6500 kbps") == 6_500_000)
    // A sound track's rate isn't the picture's, wherever it stands beside its codec.
    for text in ["Movie 4K AAC 320kbps", "DDP5.1 768kbps", "1509kbps DTS", "音频码率：640K", "TrueHD 7.1 5Mbps", "192kbps",
                 "Movie 4K Audio bitrate: 768kbps", "Audio Bit Rate 1.5Mbps"] {
        #expect(VideoQualityHint.bitrate(text) == nil, "\(text)")
    }
    #expect(VideoQualityHint.bitrate("4K 25Mbps DDP5.1 768kbps") == 25_000_000)
    #expect(VideoQualityHint.bitrate("AAC 320kbps 4K 25Mbps") == 25_000_000)
    #expect(VideoQualityHint.bitrate("8Mbps AAC") == 8_000_000)
    #expect(VideoQualityHint.bitrate("Audio bitrate: 768kbps, video bitrate: 12Mbps") == 12_000_000)
    #expect(VideoQualityHint.bitrate("[850MB] 第8集") == nil)
    #expect(VideoQualityHint.highestBitrateFirst(["a", "b 1GB", "c 8Mbps", "d 3GB", "e 25 Mbps"], text: { $0 })
            == ["e 25 Mbps", "c 8Mbps", "d 3GB", "b 1GB", "a"])
    #expect(VideoQualityHint.highestBitrateFirst(["a AAC 320kbps", "b 1GB"], text: { $0 }) == ["b 1GB", "a AAC 320kbps"])
}
