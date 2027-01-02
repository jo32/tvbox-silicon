import Foundation
import Testing
@testable import TVCore

@Test func playlistGroupsKeepTheOrderThePlaylistListsThemIn() {
    // #11911: an m3u's group-title order (a txt list's #genre# order), not alphabetical:
    // the live list sorted the groups, so 4K and MPD-… came before the CCTV group listed first.
    func channel(_ name: String, _ group: String) -> Channel {
        Channel(name: name, group: group, url: URL(string: "https://example.com/\(name)")!)
    }
    let channels = [channel("cctv1", "央视"), channel("cctv2", "央视"), channel("film", "4K 频道"),
                    channel("sport", "MPD-Sport"), channel("cctv5", "央视"), channel("local", "地方台")]
    #expect(LiveLineup.groupOrder(of: channels) == ["央视", "4K 频道", "MPD-Sport", "地方台"])
    #expect(LiveLineup(title: "TV", channels: channels).groups == ["央视", "4K 频道", "MPD-Sport", "地方台"])
    #expect(LiveLineup.groupOrder(of: []).isEmpty)
}
