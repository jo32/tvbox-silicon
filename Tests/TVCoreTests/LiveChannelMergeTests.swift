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
    // A third digit is not CCTV-12: CCTV123 keys as itself, never into CCTV12's lines.
    #expect(key("CCTV123") == "CCTV123" && key("CCTV123") != key("CCTV-12"))
    #expect(key("CCTV-123") != key("CCTV12") && key("CCTV1234") != key("CCTV12"))
    #expect(key("CCTV-17 财经") == "CCTV17" && key("CCTV12财经") == "CCTV12")
    // Picture words at the end, script and width.
    #expect(key("湖南卫视 HD") == key("湖南卫视"))
    #expect(key("湖南衛視 4K") == key("湖南卫视"))
    #expect(key("凤凰卫视中文台") != key("凤凰卫视资讯台"))
    #expect(key("东方卫视(备用)") == key("东方卫视"))
    // A name that is only picture words stays itself.
    #expect(key("4K") == "4K")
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
