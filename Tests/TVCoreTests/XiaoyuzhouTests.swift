import Foundation
import Testing
@testable import TVCore

// #8283: Xiaoyuzhou FM (小宇宙) show and episode pages open as podcasts.

private func html(_ payload: String) -> Data {
    "<!DOCTYPE html><html><body><div id=\"__next\"></div><script id=\"__NEXT_DATA__\" type=\"application/json\">\(payload)</script></body></html>"
        .data(using: .utf8)!
}

private let showPayload = """
{"props":{"pageProps":{"podcast":{
  "type":"PODCAST","pid":"5e4ee557418a84a0466737b7","title":"忽左忽右","author":"JustPod",
  "brief":"基于经验视角提供内容的文化类播客","description":"「忽左忽右」是一档文化沙龙类播客节目。","latestEpisodePubDate":"2026-12-18T09:25:40.409Z",
  "image":{"picUrl":"https://image.xyzcdn.net/FrYMqb37Wg_LA8aenDJJ8SFGsjea","width":1400,"height":1400},
  "episodes":[
    {"eid":"6b24f52bf59d3cbe226e3b82","pid":"5e4ee557418a84a0466737b7","title":"525 谁毁灭了镐京",
     "description":"<p>- 导语 -</p><p>西周历史与青铜器铭文。</p>","duration":6318,
     "enclosure":{"url":"https://media.xyzcdn.net/5e4ee557418a84a0466737b7/nu99sg.m4a"},
     "isPrivateMedia":false,"media":{"mimeType":"audio/mp4"},"pubDate":"2026-12-18T09:25:40.409Z","status":"NORMAL","payType":"FREE"},
    {"eid":"dup-episode","pid":"5e4ee557418a84a0466737b7","title":"重复的一集",
     "enclosure":{"url":"https://media.xyzcdn.net/5e4ee557418a84a0466737b7/nu99sg.m4a"},
     "isPrivateMedia":false,"media":{"mimeType":"audio/mp4"},"pubDate":"2026-12-18T09:25:40.409Z"},
    {"eid":"private-episode","pid":"5e4ee557418a84a0466737b7","title":"私密单集",
     "enclosure":{"url":"https://media.xyzcdn.net/5e4ee557418a84a0466737b7/private.m4a"},
     "isPrivateMedia":true,"media":{"mimeType":"audio/mp4"},"pubDate":"2026-12-19T00:00:00.000Z"},
    {"eid":"no-enclosure","pid":"5e4ee557418a84a0466737b7","title":"没有音频",
     "isPrivateMedia":false,"media":{"mimeType":"audio/mp4"},"pubDate":"2026-12-16T00:00:00.000Z"},
    {"eid":"older-episode","pid":"5e4ee557418a84a0466737b7","title":"524 更早的一集",
     "description":"","duration":0,
     "enclosure":{"url":"https://media.xyzcdn.net/5e4ee557418a84a0466737b7/older.mp3"},
     "isPrivateMedia":false,"media":{"mimeType":"audio/mpeg"},"pubDate":"2026-12-11T08:00:00Z","status":"NORMAL"}
  ]
}}}}
"""

@Test func xiaoyuzhouMapsShowAndEpisodes() throws {
    let page = URL(string: "https://www.xiaoyuzhoufm.com/podcast/5e4ee557418a84a0466737b7")!
    let (show, episodes) = try Xiaoyuzhou.parse(html: html(showPayload), page: page)
    #expect(show.feed == page)
    #expect(show.title == "忽左忽右")
    #expect(show.author == "JustPod")
    #expect(show.summary == "「忽左忽右」是一档文化沙龙类播客节目。")
    #expect(show.image?.absoluteString == "https://image.xyzcdn.net/FrYMqb37Wg_LA8aenDJJ8SFGsjea")
    #expect(show.link == page)
    #expect(show.latest == Xiaoyuzhou.parseDate("2026-12-18T09:25:40.409Z"))
    #expect(show.feed.absoluteString.contains("/podcast/5e4ee557418a84a0466737b7"))

    // Newest first; the private, the enclosure-less and the duplicate episode are left out.
    #expect(episodes.map(\.guid) == ["6b24f52bf59d3cbe226e3b82", "older-episode"])
    let newest = episodes[0]
    #expect(newest.feed == page)
    #expect(newest.title == "525 谁毁灭了镐京")
    #expect(newest.audio.absoluteString == "https://media.xyzcdn.net/5e4ee557418a84a0466737b7/nu99sg.m4a")
    #expect(newest.type == "audio/mp4")
    #expect(newest.duration == 6318)
    #expect(newest.published == Xiaoyuzhou.parseDate("2026-12-18T09:25:40.409Z"))
    #expect(newest.summary == "- 导语 -\n西周历史与青铜器铭文。")
    #expect(newest.link?.absoluteString == "https://www.xiaoyuzhoufm.com/episode/6b24f52bf59d3cbe226e3b82")
    let older = episodes[1]
    #expect(older.type == "audio/mpeg")
    #expect(older.duration == nil)
    #expect(older.summary == nil)
    #expect(older.published == Xiaoyuzhou.parseDate("2026-12-11T08:00:00Z"))
}

@Test func xiaoyuzhouReadsEpisodePagesToTheirShow() throws {
    let episodePayload = """
    {"props":{"pageProps":{"statusCode":200,"episode":{
      "eid":"6b24f52bf59d3cbe226e3b82","pid":"5e4ee557418a84a0466737b7","title":"525 谁毁灭了镐京",
      "podcast":{"pid":"5e4ee557418a84a0466737b7","title":"忽左忽右","author":"JustPod"}
    }}}}
    """
    #expect(Xiaoyuzhou.episodePid(html: html(episodePayload)) == "5e4ee557418a84a0466737b7")
    // A show page has no episode to read.
    #expect(Xiaoyuzhou.episodePid(html: html(showPayload)) == nil)
    // The nested podcast also names the show when the episode's own pid is missing.
    let nestedOnly = #"{"props":{"pageProps":{"episode":{"eid":"e1","podcast":{"pid":"pid-from-podcast"}}}}}"#
    #expect(Xiaoyuzhou.episodePid(html: html(nestedOnly)) == "pid-from-podcast")
    #expect(Xiaoyuzhou.podcastPageURL(pid: "pid-from-podcast")?.absoluteString == "https://www.xiaoyuzhoufm.com/podcast/pid-from-podcast")
}

@Test func xiaoyuzhouRecognizesOnlyShowAndEpisodeLinks() {
    let show = URL(string: "https://www.xiaoyuzhoufm.com/podcast/5e4ee557418a84a0466737b7")!
    let episode = URL(string: "https://xiaoyuzhoufm.com/episode/6b24f52bf59d3cbe226e3b82")!
    #expect(Xiaoyuzhou.link(show) == .podcast(pid: "5e4ee557418a84a0466737b7"))
    #expect(Xiaoyuzhou.link(episode) == .episode(eid: "6b24f52bf59d3cbe226e3b82"))
    #expect(Xiaoyuzhou.isXiaoyuzhou(show) && Xiaoyuzhou.isXiaoyuzhou(episode))
    #expect(Xiaoyuzhou.link(URL(string: "https://www.xiaoyuzhoufm.com/")!) == nil)
    #expect(Xiaoyuzhou.link(URL(string: "https://www.xiaoyuzhoufm.com/podcast/")!) == nil)
    #expect(Xiaoyuzhou.link(URL(string: "https://www.xiaoyuzhoufm.com/user/abc")!) == nil)
    #expect(Xiaoyuzhou.link(URL(string: "https://podcasts.apple.com/cn/podcast/x/id123")!) == nil)
    #expect(!Xiaoyuzhou.isXiaoyuzhou(URL(string: "https://notxiaoyuzhoufm.com/podcast/abc")!))
    #expect(Xiaoyuzhou.link(inText: "在《忽左忽右》听 https://www.xiaoyuzhoufm.com/podcast/5e4ee557418a84a0466737b7。") == show)
    #expect(Xiaoyuzhou.link(inText: "https://www.xiaoyuzhoufm.com/episode/6b24f52bf59d3cbe226e3b82)") == episode)
    #expect(Xiaoyuzhou.link(inText: "https://example.com/podcast/abc") == nil)
}

@Test func xiaoyuzhouRejectsPagesWithoutShowData() {
    let page = URL(string: "https://www.xiaoyuzhoufm.com/podcast/abc")!
    let plain = "<!DOCTYPE html><html><body>403 · access denied</body></html>".data(using: .utf8)!
    let brokenJSON = html("{not json")
    let noPodcast = html(#"{"props":{"pageProps":{"statusCode":404}}}"#)
    let emptyPodcast = html(#"{"props":{"pageProps":{"podcast":{}}}}"#)
    for data in [plain, brokenJSON, noPodcast, emptyPodcast] {
        #expect(throws: PodcastFeedError.self) { _ = try Xiaoyuzhou.read(data, page: page, feed: page) }
    }
    #expect(!Xiaoyuzhou.isXiaoyuzhou(URL(string: "https://www.xiaoyuzhoufm.com.evil.example/podcast/a")!))
}

@Test func xiaoyuzhouShowPageStandsForItself() async {
    let show = URL(string: "https://www.xiaoyuzhoufm.com/podcast/5e4ee557418a84a0466737b7")!
    let resolved = await Xiaoyuzhou.podcastFeedURL(for: show)
    #expect(resolved == show)
    let other = URL(string: "https://example.com/feed.xml")!
    let resolvedOther = await Xiaoyuzhou.podcastFeedURL(for: other)
    #expect(resolvedOther == nil)
}
