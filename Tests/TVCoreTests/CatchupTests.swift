import Foundation
import Testing
@testable import TVCore

private let catchupStart = Date(timeIntervalSince1970: 1_700_000_000)
private let catchupShow = Programme(title: "Evening news", start: catchupStart, end: catchupStart.addingTimeInterval(3600))
private let catchupNow = catchupStart.addingTimeInterval(7200)
private func catchupChannel(_ declaration: String, address: String = "https://tv.example/live/index.m3u8?sig=live%2F%2b+A") throws -> Channel {
    try Playlist.parse("#EXTM3U\n#EXTINF:-1 \(declaration),News\n\(address)", origin: URL(string: "https://list.example/tv.m3u")!)[0]
}

@Test func catchupRequiresDeclaredSupportedTemplateAndEndedProgramme() throws {
    let plain = try catchupChannel("")
    #expect(ProgramCatchup.replay(plain, programme: catchupShow, now: catchupNow) == nil)
    #expect(!ProgramCatchup.supports(try catchupChannel(#"not-catchup-source="/{utc}""#)))
    let titleOnly = try Playlist.parse("#EXTM3U\n#EXTINF:-1,Title catchup-source=\"/{utc}\"\nhttps://tv.example/live.m3u8", origin: URL(string: "https://list.example/list.m3u")!)[0]
    #expect(!ProgramCatchup.supports(titleOnly))
    for declaration in [#"catchup="default""#, #"catchup="unknown" catchup-source="?start={utc}""#,
                        #"catchup="append" catchup-source="?start={unknown}""#,
                        #"catchup="append" catchup-source="?start={utc}" catchup-days="0""#,
                        #"catchup="append" catchup-source="?start={utc}" catchup-days="-1""#,
                        #"catchup="append" catchup-source="?start={utc}" catchup-days="bad""#] {
        #expect(ProgramCatchup.replay(try catchupChannel(declaration), programme: catchupShow, now: catchupNow) == nil)
    }
    let channel = try catchupChannel(#"catchup="append" catchup-source="?start={utc}&end={utcend}""#)
    #expect(ProgramCatchup.replay(channel, programme: catchupShow, now: catchupStart) == nil)
    #expect(ProgramCatchup.replay(channel, programme: Programme(title: "bad", start: catchupStart, end: catchupStart), now: catchupNow) == nil)
    #expect(ProgramCatchup.replay(channel, programme: catchupShow, now: catchupShow.end) != nil)
    #expect(ProgramCatchup.replay(channel, programme: catchupShow, now: catchupNow) != nil) // omitted retention is allowed
}

@Test func catchupAppendKeepsSignedQueryAndReplacesOnlyPath() throws {
    let live = try catchupChannel(#"catchup="append" catchup-source="?begin=${utc}&end={utcend}&duration={duration}" catchup-replace="live,replay" catchup-days="3""#)
    let replay = try #require(ProgramCatchup.replay(live, programme: catchupShow, now: catchupNow))
    #expect(replay.url.absoluteString == "https://tv.example/replay/index.m3u8?sig=live%2F%2b+A&begin=1700000000&end=1700003600&duration=3600")
    #expect(replay.replay?.channelID == live.id && replay.replay?.start == catchupShow.start && replay.replay?.end == catchupShow.end)
    #expect(replay.alternates.isEmpty && replay.catchup == nil && replay.historyContext == nil)
    #expect(ProgramCatchup.replay(replay, programme: catchupShow, now: catchupNow) == nil)
    #expect(LiveLineup(title: "TV", channels: [live]).position(of: replay) == nil)
    #expect(ProgramCatchup.replay(live, programme: catchupShow, now: catchupStart.addingTimeInterval(3 * 86400)) != nil)
    #expect(ProgramCatchup.replay(live, programme: catchupShow, now: catchupStart.addingTimeInterval(3 * 86400 + 1)) == nil)
}

@Test func catchupDatesUseSourceTimeZoneAcrossMidnightAndDST() throws {
    let formatter = ISO8601DateFormatter()
    let start = try #require(formatter.date(from: "2026-03-08T06:30:00Z"))
    let show = Programme(title: "DST", start: start, end: start.addingTimeInterval(7200))
    let channel = try catchupChannel(#"catchup-source="/replay/{(b)yyyy-MM-ddTHH:mm:ss}/{(e)yyyy-MM-ddTHH:mm:ss}?duration={duration}" catchup-timezone="America/New_York""#)
    let replay = try #require(ProgramCatchup.replay(channel, programme: show, now: show.end))
    #expect(replay.url.absoluteString == "https://tv.example/replay/2026-03-08T01:30:00/2026-03-08T04:30:00?duration=7200")
    let midnight = try #require(formatter.date(from: "2026-11-25T15:30:00Z"))
    let overnight = Programme(title: "Overnight", start: midnight, end: midnight.addingTimeInterval(3600))
    let china = try catchupChannel(#"catchup-source="/{(b)yyyyMMddHHmmss}/{(e)yyyyMMddHHmmss}" catchup-timezone="Asia/Shanghai""#)
    #expect(ProgramCatchup.replay(china, programme: overnight, now: overnight.end)?.url.path == "/20261125233000/20261126003000")
    let badZone = try catchupChannel(#"catchup-source="/{utc}" catchup-timezone="not-a-zone""#)
    #expect(!ProgramCatchup.supports(badZone))
}

@Test func catchupHeadersDoNotCrossOriginAndFavoritesRoundTrip() throws {
    var channel = try catchupChannel(#"catchup-source="https://other.example/{utc}""#, address: "https://tv.example/live.m3u8|Authorization=Bearer%20private&Cookie=private&User-Agent=TV")
    var replay = try #require(ProgramCatchup.replay(channel, programme: catchupShow, now: catchupNow))
    #expect(replay.headers["Authorization"] == nil && replay.headers["Cookie"] == nil && replay.headers["User-Agent"] == "TV")
    channel = try catchupChannel(#"catchup-source="/replay/{utc}""#, address: "https://tv.example/live.m3u8|Authorization=Bearer%20private")
    replay = try #require(ProgramCatchup.replay(channel, programme: catchupShow, now: catchupNow))
    #expect(replay.headers["Authorization"] == "Bearer private")
    for value in [channel, replay] {
        #expect(try JSONDecoder().decode(Channel.self, from: JSONEncoder().encode(value)) == value)
    }
    let old = Data(#"{"name":"Old","group":"TV","url":"https://tv.example/old.m3u8","headers":{},"alternates":[{"url":"https://tv.example/alt.m3u8","headers":{}}]}"#.utf8)
    let decoded = try JSONDecoder().decode(Channel.self, from: old)
    #expect(decoded.catchup == nil && decoded.replay == nil && decoded.lines[1].catchup == nil)
}
