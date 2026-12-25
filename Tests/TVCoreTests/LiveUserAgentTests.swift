import Foundation
import Testing
@testable import TVCore

/// #6614: the typed agent fills in only where nothing names one.
@Test func theTypedAgentStandsInForAMissingOne() {
    #expect(LiveUserAgent.filled([:], typed: " okhttp/3.12.13 ") == ["User-Agent": "okhttp/3.12.13"])
    #expect(LiveUserAgent.filled(["Referer": "https://a.example"], typed: "VLC/3") == ["Referer": "https://a.example", "User-Agent": "VLC/3"])
    #expect(LiveUserAgent.filled(["user-agent": "own"], typed: "VLC/3") == ["user-agent": "own"])
    for typed in [nil, "", "  ", "a\nCookie: b", "中文"] as [String?] { #expect(LiveUserAgent.filled([:], typed: typed).isEmpty) }
}

/// A header an address writes in lower case is still its own: two agents on one request, and the typed one could win.
@Test func anAddressKeepsTheAgentItNamesInAnyCase() throws {
    let list = """
    #EXTM3U
    #EXTINF:-1 group-title="News",One
    https://one.example/a.m3u8|user-agent=own
    #EXTINF:-1 group-title="News",One
    https://one.example/b.m3u8
    #EXTINF:-1 group-title="News" http-user-agent="entry",Two
    https://two.example/c.m3u8
    """
    let parsed = try Playlist.parse(list, origin: URL(string: "https://list.example/l.m3u"))
    var channels = parsed
    LiveUserAgent.fill(&channels, typed: "VLC/3")
    #expect(channels.map(\.headers) == [["user-agent": "own"], ["User-Agent": "entry"]])
    #expect(channels.first?.alternates.map(\.headers) == [["User-Agent": "VLC/3"]])
    var untouched = parsed
    LiveUserAgent.fill(&untouched, typed: "")
    #expect(untouched == parsed)
}
