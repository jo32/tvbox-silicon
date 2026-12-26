import Foundation
import Testing
@testable import TVCore

private func channel(_ name: String, _ address: String, group: String = "News") -> Channel {
    Channel(name: name, group: group, url: URL(string: address)!)
}

/// #10028, #9753: the channels watched lately, newest first, each once.
@Test func recentChannelsKeepEachOnce() throws {
    let one = LastLiveChannel(source: "a", channel: channel("One", "https://x.test/1?t=1"))
    let two = LastLiveChannel(source: "a", channel: channel("Two", "https://x.test/2"))
    var list = RecentLiveChannels.adding(two, to: RecentLiveChannels.adding(one, to: []))
    #expect(list.map(\.channel.name) == ["Two", "One"])
    // A renewed address is the same channel, kept with the new address.
    list = RecentLiveChannels.adding(LastLiveChannel(source: "a", channel: channel("One", "https://x.test/1?t=2")), to: list)
    #expect(list.map(\.channel.name) == ["One", "Two"])
    #expect(list[0].channel.url.query() == "t=2")
    // Picked again from the favorites, it keeps the playlist it came from.
    list = RecentLiveChannels.adding(LastLiveChannel(source: "", channel: two.channel), to: list)
    #expect(list[0] == two)
    // The same name in another playlist is another channel.
    list = RecentLiveChannels.adding(LastLiveChannel(source: "b", channel: channel("Two", "https://y.test/2")), to: list)
    #expect(list.count == 3)
    for index in 0..<40 { list = RecentLiveChannels.adding(LastLiveChannel(source: "", channel: channel("R\(index)", "https://r.test/\(index)")), to: list) }
    #expect(list.count == RecentLiveChannels.limit)
    #expect(list[0].channel.name == "R39")

    let suite = "recent-live-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(RecentLiveChannels.load(from: defaults).isEmpty)
    RecentLiveChannels.save(list, to: defaults)
    #expect(RecentLiveChannels.load(from: defaults) == list)
    RecentLiveChannels.save([], to: defaults)
    #expect(defaults.object(forKey: RecentLiveChannels.key) == nil)
}

/// #9916, #9266: a slide sideways changes the live channel once it is long or quick enough.
@Test func liveChannelSwipe() {
    #expect(LiveChannelSwipe.goesBack(moved: -120, velocity: 0, width: 390) == false)
    #expect(LiveChannelSwipe.goesBack(moved: 120, velocity: 0, width: 390) == true)
    #expect(LiveChannelSwipe.goesBack(moved: -30, velocity: -900, width: 390) == false)
    #expect(LiveChannelSwipe.goesBack(moved: -30, velocity: -100, width: 390) == nil)
    // On its way back.
    #expect(LiveChannelSwipe.goesBack(moved: -150, velocity: 400, width: 390) == nil)
    #expect(LiveChannelSwipe.goesBack(moved: 0, velocity: 900, width: 390) == nil)
    #expect(LiveChannelSwipe.goesBack(moved: 100, velocity: 0, width: 0) == nil)
    #expect(LiveChannelSwipe.travel(moved: -20, width: 390) < 0.5)
    #expect(LiveChannelSwipe.travel(moved: -400, width: 390) == 1)
    #expect(LiveChannelSwipe.reach(width: 1200) == 110)
}

/// #8217: one film's qualities listed as its episodes share the subtitle picked for it; real episodes don't.
@Test func qualitiesShareTheSubtitlePick() {
    for name in ["720P", "1080P 超清专线", "4K", "蓝光", "高清 线路", "HD", "超清（1080p）"] {
        #expect(SubtitleFileChoiceStore.episode(id: "e1", name: name) == nil, "\(name)")
    }
    for name in ["第1集", "01", "1080P 02", "第2集 1080P", "正片", "Shadow", "", "HD中字", "[386.1MB]05.mkv", "2160年"] {
        #expect(SubtitleFileChoiceStore.episode(id: "e1", name: name) == "e1", "\(name)")
    }
    #expect(SubtitleFileChoiceStore.episode(id: nil, name: nil) == nil)
}

/// #10136: the words typed for a subtitle search.
@Test func editedSubtitleWords() throws {
    let hint = SubtitleHint(title: "Old", season: 2, episode: 3, imdbID: "tt1", tmdbID: 5, fileName: "old.mkv")
    let other = try #require(hint.edited(title: " New ", season: "", episode: "4"))
    #expect(other.title == "New" && other.season == 1 && other.episode == 4)
    #expect(other.tmdbID == nil && other.imdbID == nil && other.fileName == nil)
    let same = try #require(hint.edited(title: "Old", season: "2", episode: "9"))
    #expect(same.tmdbID == 5 && same.episode == 9 && same.season == 2)
    #expect(hint.edited(title: "  ", season: "", episode: "") == nil)
    #expect(hint.edited(title: "Old", season: "", episode: "")?.season == nil)
}

/// The player's list of a platform's rooms goes on past the page it was opened from, and isn't split by game (#10093).
@MainActor @Test func aPlatformsRoomsGoOnInThePlayer() async {
    @Sendable func room(_ id: Int, _ group: String = "") -> Channel { Channel(name: "\(id)", group: group, url: URL(string: "demo-live://room/\(id)")!) }
    actor Pages { var asked: [Int] = []; func ask(_ page: Int) throws { asked.append(page); if asked.count == 1 { throw URLError(.timedOut) } } }
    let pages = Pages()
    let pager = LiveRoomPager(after: 2) { page in try await pages.ask(page); return page == 3 ? [room(2), room(3), room(3), room(4)] : [room(1)] }
    var lineup = LiveLineup(title: "Rooms", channels: [room(1, "A"), room(2, "B")], isRooms: true, more: pager)
    #expect(lineup.groups.isEmpty && LiveLineup(title: "", channels: lineup.channels).groups == ["A", "B"])
    // A page that fails is asked for again.
    #expect(await pager.next(after: lineup.channels).isEmpty)
    lineup = lineup.adding(await pager.next(after: lineup.channels))
    #expect(lineup.channels.map(\.name) == ["1", "2", "3", "4"] && lineup.isRooms && lineup.more === pager)
    #expect(lineup.neighbor(of: room(2, "B"), back: false)?.name == "3")
    // Rooms it already has: the end, not asked for again.
    #expect(await pager.next(after: lineup.channels).isEmpty)
    #expect(await pager.next(after: lineup.channels).isEmpty)
    #expect(await pages.asked == [3, 3, 4])
}
