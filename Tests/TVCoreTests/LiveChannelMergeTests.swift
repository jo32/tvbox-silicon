import Foundation
import Testing
@testable import TVCore

@Test func channelNamesMergeAcrossTheWaysPlaylistsWriteThem() {
    let key = LiveChannelName.key
    // #5947: one CCTV-1 however it is written.
    #expect(Set(["CCTV-1", "CCTV1", "CCTV-1 综合", "cctv1 HD", "CCTV 1【高清】", "ＣＣＴＶ－１", "CCTV-1综合频道 1080P"].map(key)) == ["CCTV1"])
    // Not one channel: 5 and 5+, 4 and 4K, 1 and 10.
    #expect(key("CCTV-5") != key("CCTV-5+ 体育赛事"))
    #expect(key("CCTV5+") == key("CCTV-5+"))
    #expect(key("CCTV-4K 超高清") == "CCTV4K" && key("CCTV-4") == "CCTV4")
    #expect(key("CCTV-1") != key("CCTV-10"))
    // Picture words at the end, script and width.
    #expect(key("湖南卫视 HD") == key("湖南卫视"))
    #expect(key("湖南衛視 4K") == key("湖南卫视"))
    #expect(key("凤凰卫视中文台") != key("凤凰卫视资讯台"))
    #expect(key("东方卫视(备用)") == key("东方卫视"))
    // A name that is only picture words stays itself.
    #expect(key("4K") == "4K")
}

@Test func aChannelsNameGivesItsPicture() {
    let quality = LiveChannelName.quality
    #expect(quality("CCTV5 1080P") == "1080P" && quality("湖南卫视【4K】") == "4K" && quality("CCTV1 HD") == "HD" && quality("CCTV1HD") == "HD")
    // The exact word before the loose one, and the longer before the one inside it.
    #expect(quality("CCTV-1 高清 1080P") == "1080P" && quality("东方卫视 FHD") == "FHD" && quality("CCTV-4K 超高清") == "4K")
    #expect(quality("翡翠台 藍光") == "蓝光")
    #expect(quality("湖南卫视") == nil && quality("CCTV-4 KTV") == nil && quality("CCTV-14KM") == nil && quality("SHD TV") == nil)
}

@Test func mergedLinesKeepThePictureTheirPlaylistsNamesGive() async {
    let a = LiveSource(name: "A", url: URL(string: "https://a.example/a.m3u")!)
    let b = LiveSource(name: "B", url: URL(string: "https://b.example/b.m3u")!)
    let own = channel("CCTV-5 HD", "https://a.example/5.m3u8", source: a.id)
    let lists: [String: [Channel]] = [
        a.id: [own],
        b.id: [channel("CCTV5 4K", "https://b.example/5-4k.m3u8", source: b.id), channel("CCTV5", "https://b.example/5.m3u8", source: b.id)],
    ]
    let index = LiveLineIndex()
    #expect(index.qualities(of: [own], for: own) == ["HD"])
    index.refresh([a, b]) { lists[$0.id] ?? [] }
    for _ in 0..<200 where index.count == 0 { try? await Task.sleep(for: .milliseconds(10)) }
    let lines = index.lines(for: own, merging: true, hidden: [])
    #expect(lines.count == 3 && index.qualities(of: lines, for: own) == ["HD", "4K", nil])
    // One address both list, played from the second playlist: the name it has there counts, not the first one's.
    let shared = channel("CCTV-6 4K", "https://cdn.example/6.m3u8", source: b.id)
    let both = LiveLineIndex()
    both.refresh([a, b]) { source in
        source.id == a.id ? [channel("CCTV-6 HD", "https://cdn.example/6.m3u8", source: a.id)]
            : [shared, channel("CCTV-6", "https://b.example/6.m3u8", source: b.id)]
    }
    for _ in 0..<200 where both.count == 0 { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(both.qualities(of: both.lines(for: shared, merging: true, hidden: []), for: shared) == ["4K", nil])
    // Without the index, another playlist's line doesn't take this one's picture.
    #expect(LiveLineIndex().qualities(of: lines, for: own) == ["HD", nil, nil])
    // Another playlist's line standing first is still that playlist's: the channel opened says which lines are its own.
    #expect(LiveLineIndex().qualities(of: lines.reversed(), for: own) == [nil, nil, "HD"])
    #expect(index.qualities(of: lines.reversed(), for: own) == [nil, "4K", "HD"])
    #expect(LiveLineIndex().qualities(of: Array(lines.dropFirst()), for: own) == [nil, nil])
}

private func channel(_ name: String, _ url: String, source: String = "a", alternates: [String] = [], headers: [String: String] = [:]) -> Channel {
    var channel = Channel(name: name, group: "央视", url: URL(string: url)!, headers: headers)
    channel.alternates = alternates.map { ChannelLine(url: URL(string: $0)!, headers: headers) }
    channel.sourceID = source
    return channel
}

@Test func mergedLinesComeAfterTheChannelsOwnWithTheirOwnHeaders() async {
    let a = LiveSource(name: "A", url: URL(string: "https://a.example/a.m3u")!)
    let b = LiveSource(name: "B", url: URL(string: "https://b.example/b.m3u")!, headers: ["User-Agent": "B"])
    let lists: [String: [Channel]] = [
        a.id: [channel("CCTV-1", "https://a.example/1.m3u8", source: a.id, alternates: ["https://a.example/1b.m3u8"]),
               channel("CCTV-3", "https://a.example/3.m3u8", source: a.id)],
        b.id: [channel("CCTV1 综合", "https://b.example/1.m3u8", source: b.id, headers: ["User-Agent": "B"]),
               channel("CCTV-2", "https://b.example/2.m3u8", source: b.id)],
    ]
    let built = await LiveLineIndex.build([a, b], perChannel: 16, total: 1000) { lists[$0.id] ?? [] }
    #expect(built.entries["CCTV1"]?.count == 3)
    // Names only one playlist lists aren't kept.
    #expect(built.entries["CCTV2"] == nil && built.entries["CCTV3"] == nil)
    // Headers are kept once per distinct set.
    #expect(built.headers.count == 2)
    let index = LiveLineIndex()
    index.refresh([a, b]) { lists[$0.id] ?? [] }
    for _ in 0..<200 where index.count == 0 { try? await Task.sleep(for: .milliseconds(10)) }
    let own = lists[a.id]![0]
    let lines = index.lines(for: own, merging: true, hidden: [])
    #expect(lines.map(\.url.absoluteString) == ["https://a.example/1.m3u8", "https://a.example/1b.m3u8", "https://b.example/1.m3u8"])
    // The other playlist's line keeps that playlist's headers, and says where it came from.
    #expect(lines.count == 3 && lines[2].headers["User-Agent"] == "B" && lines[2].sourceID == b.id)
    // The channel itself stays what it is, so a favorite of it still matches.
    #expect(lines.first?.id == own.id)
    // Off: only its own lines.
    #expect(index.lines(for: own, merging: false, hidden: []).count == 2)
}

@Test func hiddenLinesAreLeftOutButNeverAll() {
    let own = channel("CCTV-1", "https://a.example/1.m3u8", alternates: ["https://a.example/1b.m3u8"])
    let some = LiveLineIndex.lines(own: own, others: [], hidden: ["https://a.example/1.m3u8"])
    #expect(some.map(\.url.absoluteString) == ["https://a.example/1b.m3u8"])
    let none = LiveLineIndex.lines(own: own, others: [], hidden: ["https://a.example/1.m3u8", "https://a.example/1b.m3u8"])
    #expect(none.count == 2)
}

@Test func theIndexIsBounded() async {
    let a = LiveSource(name: "A", url: URL(string: "https://a.example/a.m3u")!)
    let b = LiveSource(name: "B", url: URL(string: "https://b.example/b.m3u")!)
    // Each: 10 lines of CCTV-1, then 50 channels. A keeps 60; B 6 more CCTV-1 lines (16 a channel), then 4 channels (70).
    let built = await LiveLineIndex.build([a, b], perChannel: 16, total: 70) { source in
        (0..<10).map { channel("CCTV-1", "https://\(source.name).example/\($0).m3u8", source: source.id) }
            + (0..<50).map { channel("Channel \($0)", "https://\(source.name).example/c\($0).m3u8", source: source.id) }
    }
    #expect(built.entries["CCTV1"]?.count == 16)
    #expect(built.entries.count == 5)
    #expect(built.entries.values.reduce(0) { $0 + $1.count } == 24)
}

@Test func hiddenLinesAreKeptByTheChannelsMergedName() throws {
    let defaults = try #require(UserDefaults(suiteName: "hidden-lines-\(UUID())"))
    let hidden = HiddenChannelLines(defaults: defaults)
    let one = channel("CCTV-1", "https://a.example/1.m3u8")
    hidden.hide([URL(string: "https://b.example/1.m3u8")!], for: one)
    // The same channel in another playlist, written another way.
    #expect(hidden.hidden(for: channel("CCTV1 HD", "https://c.example/1.m3u8")) == ["https://b.example/1.m3u8"])
    #expect(hidden.hidden(for: channel("CCTV-2", "https://c.example/2.m3u8")).isEmpty)
    hidden.showAll(for: one)
    #expect(hidden.hidden(for: one).isEmpty)
}

@Test func checkLinesTellsWhichDidNotAnswer() async {
    let probe = ChannelProbe(lifetime: 60, limit: 2, fetch: { request in
        if request.url?.host() == "dead.example" { throw URLError(.cannotConnectToHost) }
        return request.url?.lastPathComponent == "403.m3u8" ? 403 : 200
    })
    let lines = [channel("X", "https://ok.example/1.m3u8"), channel("X", "https://dead.example/1.m3u8"),
                 channel("X", "https://ok.example/403.m3u8"), channel("X", "rtmp://ok.example/live")]
    let result = await ChannelLineCheck.check(lines, probe: probe)
    #expect(result.dead.map(\.absoluteString) == ["https://dead.example/1.m3u8", "https://ok.example/403.m3u8"])
    #expect(result.total == 4 && result.answered == 2)
}
