import Testing
@testable import TVCore

/// #6614: the typed agent fills in only where nothing names one.
@Test func theTypedAgentStandsInForAMissingOne() {
    #expect(LiveUserAgent.filled([:], typed: " okhttp/3.12.13 ") == ["User-Agent": "okhttp/3.12.13"])
    #expect(LiveUserAgent.filled(["Referer": "https://a.example"], typed: "VLC/3") == ["Referer": "https://a.example", "User-Agent": "VLC/3"])
    #expect(LiveUserAgent.filled(["user-agent": "own"], typed: "VLC/3") == ["user-agent": "own"])
    for typed in [nil, "", "  ", "a\nCookie: b", "中文"] as [String?] { #expect(LiveUserAgent.filled([:], typed: typed).isEmpty) }
}
