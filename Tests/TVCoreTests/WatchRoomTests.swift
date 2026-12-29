import Foundation
import Testing
@testable import TVCore

struct WatchRoomTests {
    @Test func aSubscriptionIsLentOnlyFromAPublicAddress() throws {
        for address in ["https://source.example/sub.json?key=1", "http://203.0.114.9:8080/a", "https://source.example/iptv.m3u%7CUser-Agent=okhttp", "http://[2606:4700::1]/a"] {
            #expect(WatchShared(address: address) != nil, "\(address)")
        }
        for address in ["", "file:///tmp/a.json", "https://files.yingxia.invalid/a.json", "http://192.168.1.4/a", "http://10.0.0.2/a", "http://172.20.0.2/a", "http://127.0.0.1/a", "http://127.1/a",
                        "http://2130706433/a", "http://0x7f.1/a", "http://100.100.1.1/a", "http://nas/a", "http://nas.local/a", "http://[::1]/a", "http://[fd00::1]/a", "http://[::ffff:192.168.1.4]/a",
                        "https://me:secret@source.example/a", "https://source.example/a%7CCookie=x"] {
            #expect(WatchShared(address: address) == nil, "\(address)")
        }
        #expect(WatchShared(address: "https://source.example/", list: "http://192.168.1.4/live.m3u") == nil)
    }

    @Test func whatTheHostLendsIsRead() throws {
        let lent = try #require(WatchShared(address: "https://source.example/sub.json", site: "a", video: "42"))
        #expect(WatchCommand.share(lent).text.contains("source.example") && WatchCommand.share(nil).text == #"{"type":"share"}"#)
        let told = WatchEvent.read(#"{"type":"shared","shared":{"address":"https://source.example/sub.json","site":"a","video":"42","by":"x"}}"#)
        guard case .shared(let shared?, off: false) = told?.event else { Issue.record("not read"); return }
        #expect(shared.isSame(as: lent) && shared.by == "x")
        #expect(WatchEvent.read(#"{"type":"shared","off":true}"#)?.event == .shared(nil, off: true))
    }

    @Test func aLentSourceGetsNothingAndIsNotRemembered() async throws {
        let origin = try #require(URL(string: "https://lent-\(UUID().uuidString).example/sub.json"))
        let suite = "lent-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = DriveAccess(defaults: UserDefaults(suiteName: suite)!, ask: { _ in Issue.record("asked"); return true },
                                 loadVariables: { [SourceVariable(key: "token", value: "mine", config: nil)] }, loadCookies: { [] })
        let incognito = Incognito(defaults: defaults)
        #expect(await access.begin(config: origin).values["token"] == "mine")
        #expect(incognito.remembers(.video, origin: origin, sourceKey: "a"))
        LentSubscriptions.shared.add(origin)
        #expect(await access.begin(config: origin).values.isEmpty)
        #expect(!incognito.remembers(.video, origin: origin, sourceKey: "a"))
        #expect(!incognito.remembers(title: EpisodeSkipSettings.scope(origin: origin, source: "a", video: "1")))
        LentSubscriptions.shared.own([origin])
        #expect(incognito.remembers(.video, origin: origin, sourceKey: "a"))
    }

    @Test func aBilibiliTitleIsToldByItsID() throws {
        let lent = try #require(WatchShared(bilibili: "BV1xx411c7mD", lender: "https://source.example/sub.json"))
        #expect(lent.lends && lent.bilibili == "BV1xx411c7mD" && lent.address == "https://source.example/sub.json")
        // Nothing to lend, or an address at home: only which one it is.
        for lender in [nil, "http://192.168.1.2/sub.json"] {
            let told = try #require(WatchShared(bilibili: "season_33802", lender: lender))
            #expect(!told.lends && told.bilibili == "season_33802" && told.address == "https://www.bilibili.com/bangumi/play/ss33802")
        }
        #expect(WatchShared(bilibili: "../x", lender: "https://source.example/sub.json") == nil)
        #expect(WatchShared(address: "https://source.example/sub.json", site: "a", video: "BV1xx411c7mD")?.bilibili == nil)
        // Its parts go by name: a number in one may be in another too.
        let parts = [episode("2024 day 3"), episode("2024 day 3 (extra)")], video = Video(id: "BV1xx411c7mD", name: "Trip", episodes: parts)
        let title = WatchTitle(name: "Trip").at(parts[1], in: video)
        #expect(title.episode == nil && title.episode(in: parts) == parts[1])
    }

    /// A friend's Bilibili source runs without the viewer's own Bilibili sign-in.
    @Test func aLentBuiltInSourceGetsNoCookie() throws {
        let id = "lent" + UUID().uuidString.filter(\.isHexDigit).prefix(12), origin = try #require(URL(string: "https://\(id).example/sub.json"))
        defer { SourceAccount.signOut(id) }
        try SourceAccount(cookie: "mine=1", name: "M").save(id)
        let text = #"{"sites":[{"key":"builtin.x","name":"X","type":3,"api":"./x.js","yingxia":{"builtin":true,"account":"ID"}}]}"#.replacingOccurrences(of: "ID", with: id)
        let site = try #require(try Subscription.parse(Data(text.utf8), origin: origin).sites.first)
        #expect(try site.pluginExtension(origin: origin)?.object?["cookie"] == .string("mine=1"))
        LentSubscriptions.shared.add(origin)
        #expect(try site.pluginExtension(origin: origin)?.object?["cookie"] == .string(""))
    }

    @Test func liveChannelsAreFoundByName() {
        let mine = Channel(name: "CCTV1 HD", url: URL(string: "http://mine.example/1.m3u8")!)
        let title = WatchTitle(Channel(name: "CCTV-1 \u{7EFC}\u{5408}", url: URL(string: "http://theirs.example/key/1")!))
        #expect(title.isLive && title.room == nil && title.isChannel(mine))
        #expect(!title.isChannel(Channel(name: "CCTV-5", url: mine.url)))
        #expect(!String(decoding: try! JSONEncoder().encode(title), as: UTF8.self).contains("theirs"))
        let room = WatchTitle(Channel(name: "Ann", url: URL(string: "huya-live://room/123")!))
        #expect(room.room == "huya-live://room/123" && !room.isChannel(mine))
        #expect(room.isSame(as: WatchTitle(Channel(name: "Ann is on", url: URL(string: "huya-live://room/123")!))))
    }
    private func episode(_ name: String, flag: String = "L1") -> Episode { Episode(id: flag + name, name: name, address: "a://" + name, flag: flag) }

    @Test func aTitleNeverSaysWhereItPlaysFrom() throws {
        // Discover's own addresses use TMDB's other name.
        #expect(WatchTitle(name: "X", backdrop: URL(string: "https://images.tmdb.org/t/p/w1280/b.jpg")).backdrop?.absoluteString == "https://image.tmdb.org/t/p/w1280/b.jpg")
        let title = WatchTitle(name: "X", poster: URL(string: "https://source.example/c.jpg"), backdrop: URL(string: "https://image.tmdb.org/t/p/w1280/b.jpg"))
        #expect(title.poster == nil)
        #expect(!String(decoding: try JSONEncoder().encode(title), as: UTF8.self).contains("source.example"))
    }

    @Test func theSameEpisodeIsFoundInEachViewersSource() {
        let host = Video(id: "1", name: "Show", episodes: [episode("第1集"), episode("第2集"), episode("第3集")])
        let title = WatchTitle(name: "Show", season: 1).at(host.episodes[1], in: host)
        #expect(title.episode == 2 && title.episodeName == nil)
        #expect(title.episode(in: [episode("EP01"), episode("EP02")])?.name == "EP02")
        #expect(title.episode(in: [episode("first"), episode("second")])?.name == "second")
        #expect(title.episode(in: [episode("第1集")]) == nil)
        // A source that keeps every season under one title has a line for each.
        let seasons = [episode("第2集", flag: "第1季"), episode("第2集", flag: "第2季")]
        #expect(WatchTitle(name: "Show", season: 2, episode: 2).episode(in: seasons)?.flag == "第2季")
        // A film: every source names its one file differently.
        let film = Video(id: "2", name: "Film", episodes: [episode("HD国语")])
        let shown = WatchTitle(name: "Film").at(film.episodes[0], in: film)
        #expect(shown.episode == nil && shown.episodeName == nil)
        #expect(shown.episode(in: [episode("正片")])?.name == "正片")
    }

    @Test func aCodeIsReadFromWhatPeoplePaste() {
        #expect(WatchRoom.code(in: " k7pq 2m9x ") == "K7PQ2M9X")
        #expect(WatchRoom.code(in: "https://yingxia-watch.getmegaportal.com/K7PQ2M9X") == "K7PQ2M9X")
        #expect(WatchRoom.code(in: "yingxia://watch/K7PQ2M9X") == "K7PQ2M9X")
        #expect(WatchRoom.code(in: "https://other.example/K7PQ2M9X") == nil)
        #expect(WatchRoom.code(in: "K7PQ2M9") == nil)
        #expect(WatchRoom.code(in: "K7PQ2M90") == nil)
        #expect(AppLink(url: URL(string: "yingxia://watch/k7pq2m9x")!) == .watch("K7PQ2M9X"))
        #expect(AppLink(url: AppLink.watch("K7PQ2M9X").url) == .watch("K7PQ2M9X"))
    }

    @Test func messagesFromTheServerAreRead() throws {
        let hello = #"{"type":"hello","you":"a","now":5,"room":{"code":"K7PQ2M9X","pass":"p","title":{"name":"X"},"host":"b","locked":false,"started":true,"play":{"playing":true,"position":3,"at":1000},"people":[{"id":"a","name":"A","status":"dancing","joined":1},{"id":"b","name":"B","status":"ready","joined":2,"away":9}],"messages":[]}}"#
        guard case .hello(let you, let room)? = try #require(WatchEvent.read(hello)).event else { Issue.record("no hello"); return }
        #expect(you == "a" && room.seated.map(\.id) == ["b", "a"] && room.people[0].status == .choosing && room.people[1].isAway)
        #expect(try #require(WatchEvent.read(#"{"type":"party"}"#)).event == nil)
        #expect(WatchEvent.read("pong") == nil)
    }

    @Test func theFastestAnswerSetsTheClock() {
        var clock = WatchClock()
        clock.heard(sent: 0, server: 10_400, received: 800)
        clock.heard(sent: 1000, server: 11_020, received: 1040)
        #expect(clock.offset == 10_000)
        clock.heard(sent: 2000, server: 12_900, received: 3000)
        #expect(clock.offset == 10_000)
    }
}

struct WatchSyncTests {
    private typealias Player = WatchSync.Player
    private let room = WatchPlay(playing: true, position: 100, at: 0)
    private func at(_ position: Double, paused: Bool = false, buffering: Bool = false, active: Bool = true) -> Player {
        Player(position: position, duration: 3600, paused: paused, buffering: buffering, active: active)
    }

    @Test func aViewersPauseIsToldOnce() {
        var sync = WatchSync()
        #expect(sync.step(at(110), room: room, at: 10_000) == [])
        #expect(sync.step(at(110.4, paused: true), room: room, at: 10_500) == [.speed(nil), .tell(playing: false, position: 110.4, seek: false)])
        #expect(sync.step(at(110.4, paused: true), room: WatchPlay(playing: false, position: 110.4, at: 10_500), at: 11_000) == [])
    }

    @Test func theRoomsPauseIsFollowedAndNotToldBack() {
        var sync = WatchSync()
        _ = sync.step(at(110), room: room, at: 10_000)
        let paused = WatchPlay(playing: false, position: 110.2, at: 10_200)
        sync.roomChanged(at: 10_200)
        #expect(sync.step(at(110.5), room: paused, at: 10_500) == [.pause])
        #expect(sync.step(at(110.5, paused: true), room: paused, at: 11_000) == [])
        #expect(sync.step(at(110.5, paused: true), room: paused, at: 13_000) == [])
    }

    @Test func aViewersSkipIsToldAndASlowConnectionIsNot() {
        var sync = WatchSync()
        _ = sync.step(at(110), room: room, at: 10_000)
        #expect(sync.step(at(125.5), room: room, at: 10_500) == [.speed(nil), .tell(playing: true, position: 125.5, seek: true)])
        var slow = WatchSync()
        _ = slow.step(at(110), room: room, at: 10_000)
        #expect(slow.step(at(110, buffering: true), room: room, at: 10_500) == [])
        #expect(slow.step(at(110, buffering: true), room: room, at: 14_000) == [])
        #expect(slow.step(at(110.1), room: room, at: 14_500) == [.seek(114.8)])
    }

    @Test func aSmallLagIsCaughtUpWithoutAJump() {
        var sync = WatchSync()
        #expect(sync.step(at(109), room: room, at: 10_000) == [.speed(1.05)])
        #expect(sync.step(at(109.88), room: room, at: 10_000) == [.speed(1.05)])
        #expect(sync.step(at(110.45), room: room, at: 10_500) == [.speed(nil)])
        #expect(sync.step(at(110.75), room: room, at: 11_000) == [])
        #expect(sync.step(at(112), room: room, at: 11_500) == [.speed(0.95)])
    }

    @Test func nothingRunsBeforeTheCountdownEnds() {
        var sync = WatchSync()
        let start = WatchPlay(playing: true, position: 0, at: 5000)
        #expect(sync.step(at(0.1), room: start, at: 3000) == [.pause])
        #expect(sync.step(at(0.2, paused: true), room: start, at: 4800) == [])
        #expect(sync.step(at(0.2, paused: true), room: start, at: 5100) == [.play])
    }

    @Test func leavingTheAppPausesNobodyElse() {
        var sync = WatchSync()
        _ = sync.step(at(110), room: room, at: 10_000)
        #expect(sync.step(at(110.2, paused: true, active: false), room: room, at: 10_500) == [])
        #expect(sync.step(at(110.2, paused: true), room: room, at: 60_000) == [.seek(160), .play])
    }

    @Test func jumpsThatDontLandWaitLonger() {
        var sync = WatchSync(), jumps: [Double] = []
        for tick in 0..<60 {
            let now = 100_000 + Double(tick) * 500
            // A line so slow that every jump leaves it where it was, playing a little.
            if sync.step(at(100 + Double(tick) * 0.1), room: room, at: now).contains(where: { if case .seek = $0 { true } else { false } }) { jumps.append(now) }
        }
        #expect(jumps.count < 9)
        #expect(zip(jumps, jumps.dropFirst()).map { $1 - $0 }.last! >= 7500)
    }

    @Test func aCopyWithItsOwnIntroStaysLinedUp() {
        var sync = WatchSync()
        sync.ahead = 12
        #expect(sync.step(at(122), room: room, at: 10_000) == [])
        #expect(sync.step(at(122.2, paused: true), room: room, at: 10_500).last == .tell(playing: false, position: 110.2, seek: false))
    }

    @Test func theEndOfAnEpisodeIsNotAPause() {
        var sync = WatchSync()
        let late = WatchPlay(playing: true, position: 3590, at: 0)
        _ = sync.step(at(3599), room: late, at: 9000)
        #expect(sync.step(at(3600, paused: true), room: late, at: 10_000) == [])
    }
}
