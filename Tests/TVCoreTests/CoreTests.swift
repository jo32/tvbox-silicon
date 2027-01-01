import Foundation
import Testing
@testable import TVCore

private let base = URL(string: "https://example.com/config/main.json")!
private func fixture(_ name: String, _ ext: String) throws -> Data {
    try Data(contentsOf: #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")))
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
@Test func txtGroupsAndDeduplication() throws {
    let text = "新闻,#genre#\n一台,https://example.com/1.m3u8\n一台,https://example.com/1.m3u8\n体育,#genre#\n二台,https://example.com/2.m3u8"
    let channels = try Playlist.parse(text, origin: base)
    #expect(channels.count == 2)
    #expect(channels[0].group == "新闻")
    #expect(channels[1].group == "体育")
    // #10750: an annotated group line still names the group.
    let annotated = try Playlist.parse("抖音K歌,#genre#,DE=3\n一台,https://example.com/1.m3u8", origin: base)
    #expect(annotated.first?.group == "抖音K歌")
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

/// #11630: one `#EXTINF` with several address lines under it is one channel with several lines; the next
/// `#EXTINF` starts the next channel, and an unplayable first address doesn't lose the entry's name.
@Test func oneExtinfWithSeveralAddressesIsOneChannel() throws {
    let channels = try Playlist.parse("""
    #EXTM3U
    #EXTINF:-1 group-title="News" tvg-logo="https://example.com/logo.png",News
    https://a.example.com/news.m3u8
    https://b.example.com/news.m3u8
    https://a.example.com/news.m3u8
    #EXTINF:-1 group-title="News",Sports
    rtmp://example.com/sports
    https://a.example.com/sports.m3u8
    #EXTINF:-1,Films
    #EXTGRP:Cinema
    https://a.example.com/films.m3u8
    """, origin: base)
    #expect(channels.map(\.name) == ["News", "Sports", "Films"] && channels[2].group == "Cinema")
    #expect(channels[0].lines.map(\.url.host) == ["a.example.com", "b.example.com"])
    #expect(channels[0].logo?.absoluteString == "https://example.com/logo.png")
    #expect(channels[1].url.absoluteString == "https://a.example.com/sports.m3u8")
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
@Test func episodeFlagsAndNumericVideoIDs() throws {
    let json = try JSONDecoder().decode([String: JSONValue].self, from: Data(#"{"vod_id":123,"vod_name":"Film","vod_play_from":"A$$$B","vod_play_url":"E1$https://e.com/1.m3u8#E2$https://e.com/2.m3u8$$$Main$opaque-id","vod_content":"<p>Hello</p>"}"#.utf8))
    let video = try #require(Video(json: json, origin: base))
    #expect(video.id == "123")
    #expect(video.episodes.count == 3)
    #expect(video.episodes[2].flag == "B")
    #expect(video.episodes[2].address == "opaque-id")
    #expect(video.synopsis == "Hello")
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
