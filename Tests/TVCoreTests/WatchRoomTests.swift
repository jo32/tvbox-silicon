import Foundation
import Testing
@testable import TVCore

struct WatchRoomTests {
    @Test func remoteRoomCodeEntry() {
        #expect(WatchRoom.code(in: " k7pq-2m9x ") == "K7PQ2M9X")
        #expect(WatchRoom.code(in: WatchRoom.spaced("K7PQ2M9X")) == "K7PQ2M9X")
        for invalid in ["", "K7PQ2M9", "K7PQ2M9XX", "K7PQ0M9X"] {
            #expect(WatchRoom.code(in: invalid) == nil)
        }
    }

    @Test func roomTracksMatchAcrossSourcesWithoutSharingNames() throws {
        let host = TrackLabel.Option(displayName: "private", language: "chi", title: "SDH")
        let hint = try #require(WatchTracks.hint(host))
        #expect(hint == "zh:2")
        let options = [TrackLabel.Option(displayName: "", language: "zh", title: nil),
                       TrackLabel.Option(displayName: "", language: "zh-TW", title: "SDH")]
        #expect(WatchTracks.match(hint, in: options) == 1)
        #expect(WatchTracks.match("zh-hans:2", in: options) == nil)
        #expect(WatchTracks.match("ja:0", in: options) == nil)
    }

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
        guard case .shared(let shared?, off: false, grants: nil) = told?.event else { Issue.record("not read"); return }
        #expect(shared.isSame(as: lent) && shared.by == "x")
        #expect(WatchEvent.read(#"{"type":"shared","off":true}"#)?.event == .shared(nil, off: true, grants: nil))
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
        let text = #"{"yingxia":{"version":1},"sites":[{"key":"builtin.x","name":"X","type":3,"api":"./x.js","yingxia":{"builtin":true,"account":"ID"}}]}"#.replacingOccurrences(of: "ID", with: id)
        let document = try Subscription.parse(Data(text.utf8), origin: origin)
        let site = try #require(document.sites.first)
        // Yingxia's own subscription is the one the viewer enabled as such; only its sources get the cookie.
        let previous = CloudSources.current
        CloudSources.current = document
        defer { CloudSources.current = previous }
        #expect(try site.pluginExtension(origin: origin)?.object?["cookie"] == .string("mine=1"))
        LentSubscriptions.shared.add(origin)
        #expect(try site.pluginExtension(origin: origin)?.object?["cookie"] == .string(""))
        // Another subscription writing the same claim into an entry earns nothing: checked before
        // importing it gets an empty cookie, and merged beside Yingxia's own it is no built-in at all.
        let other = try #require(URL(string: "https://other.example/sub.json"))
        let claimed = try Subscription.parse(Data(text.replacingOccurrences(of: "builtin.x", with: "builtin.y")
            .replacingOccurrences(of: "./x.js", with: "./y.js").utf8), origin: other)
        let claimant = try #require(claimed.sites.first)
        #expect(try claimant.pluginExtension(origin: other)?.object?["cookie"] == .string(""))
        let merged = try #require(Subscription.merge([document, claimed]))
        let impostor = try #require(merged.sites.first { $0.key == "builtin.y" })
        #expect(!impostor.isBuiltIn)
        #expect(try impostor.pluginExtension(origin: other)?.object?["cookie"] != .string("mine=1"))
    }

    private func episode(_ name: String, flag: String = "L1") -> Episode { Episode(id: flag + name, name: name, address: "a://" + name, flag: flag) }

    @Test func guestUsesOnlyAvailableLinesForTheRoomEpisode() {
        let title = WatchTitle(name: "Show", season: 2, episode: 2)
        let all = [episode("EP02", flag: "夸父原1"), episode("EP02", flag: "UC"),
                   episode("EP02", flag: "第1季"), episode("EP01", flag: "HD"), episode("EP02", flag: "HD"),
                   episode("EP03", flag: "SD")]
        #expect(title.guestEpisodes(in: all, lent: false) { $0 == .uc } == [all[1], all[4], all[0]])
        #expect(title.guestEpisodes(in: all, lent: false) { _ in false } == [all[4], all[0], all[1]])
        #expect(title.guestEpisodes(in: all, lent: true) { _ in
            Issue.record("A loan asked about the viewer's accounts")
            return true
        } == [all[4]])
    }

    @Test func driveOnlyLoanIsNotReadyAndCredentialsAreNeverOffered() {
        let drives = ["Quark", "优汐", "百度网盘", "阿狸", "115网盘"].map { episode("HD", flag: $0) }
        let film = WatchTitle(name: "Film")
        #expect(film.guestEpisodes(in: drives, lent: true) { _ in true }.isEmpty)
        #expect(film.guestEpisodes(in: drives, lent: false) { _ in false } == drives)
        #expect(film.guestEpisodes(in: drives, lent: false) { $0 == .pan115 } == [drives[4]] + drives[0...3])
        let base = "https://source.example/sub"
        for suffix in ["?quarkCookie=private", "?COOKIE%3Dprivate", "%7Ccookie=private&extra=x", "?BDUSS=private"] {
            #expect(WatchShared(address: base + suffix) == nil)
            #expect(WatchShared(address: base, site: "s", video: base + suffix) == nil)
            #expect(WatchShared(address: base, list: base + suffix) == nil)
        }
    }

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

    /// A variety show's parts and cuts share a number: everyone gets the same one, or none (#11980).
    @Test func partsAndCutsOfAnEpisodeAreNotMixedUp() {
        let host = Video(id: "1", name: "Show", episodes: [episode("20261010第1期上"), episode("20261010第1期下"), episode("20261017第2期")])
        let other = [episode("[584.9MB]20261010(第1期上·捏蛋鱼医生纯享).mkv【Xz出发4/1-8期】"), episode("[5.2GB]2026.10.10_第1期上_4K_60fps.mp4【X】"),
                     episode("[5.1GB]2026.10.11_第1期下_4K_60fps.mp4【X】"), episode("第2期加更"), episode("第2期")]
        let show = WatchTitle(name: "Show", season: 4), first = show.at(host.episodes[0], in: host), second = show.at(host.episodes[1], in: host)
        #expect(!first.isSame(as: second))
        #expect(first.episode(in: other) == other[1] && second.episode(in: other) == other[2])
        #expect(first.isSame(as: show.at(other[1], in: Video(id: "2", name: "Show", episodes: other))))
        #expect(show.at(host.episodes[2], in: host).episode(in: other) == other[4])
        #expect(second.episode(in: [episode("第1期上"), episode("第1期纯享")]) == nil)
    }

    @Test func aLinedUpOffsetIsRememberedPerTitle() {
        var memory = WatchAheadMemory()
        let show = WatchTitle(name: "Show", tmdb: 42, kind: "tv", season: 1, episode: 2)
        #expect(memory.ahead(for: show) == 0)
        memory.remember(12, for: show)
        // The same copy next episode, and after a round trip through what is stored.
        #expect(memory.ahead(for: WatchTitle(name: "Show", tmdb: 42, kind: "tv", season: 1, episode: 3)) == 12)
        #expect(WatchAheadMemory.decoded(from: memory.encoded()).ahead(for: show) == 12)
        // Another season, another title and live start at zero; live keeps nothing.
        #expect(memory.ahead(for: WatchTitle(name: "Show", tmdb: 42, kind: "tv", season: 2, episode: 1)) == 0)
        #expect(memory.ahead(for: WatchTitle(name: "Film", tmdb: 42, kind: "movie")) == 0)
        memory.remember(30, for: WatchTitle(name: "Channel", kind: "live"))
        #expect(memory.ahead(for: WatchTitle(name: "Channel", kind: "live")) == 0)
        // Without TMDB the name and year tell titles apart; lining back up to zero forgets.
        let named = WatchTitle(name: "Show", year: 2024, kind: "tv", season: 1, episode: 1)
        memory.remember(-5, for: named)
        #expect(memory.ahead(for: WatchTitle(name: "Show", year: 2024, kind: "tv", season: 1, episode: 9)) == -5)
        #expect(memory.ahead(for: WatchTitle(name: "Show", year: 2025, kind: "tv", season: 1, episode: 1)) == 0)
        memory.remember(0, for: show)
        #expect(memory.ahead(for: show) == 0)
        // Nothing stored yet (an older app), or unreadable: empty, and offsets stay in the lined-up range.
        #expect(WatchAheadMemory.decoded(from: nil).ahead(for: named) == 0)
        #expect(WatchAheadMemory.decoded(from: Data("junk".utf8)).ahead(for: named) == 0)
        memory.remember(999, for: show)
        #expect(memory.ahead(for: show) == 600)
        // Full: the least recently lined up goes first.
        for id in 0...WatchAheadMemory.limit { memory.remember(1, for: WatchTitle(name: "T\(id)", tmdb: 1000 + id, kind: "movie")) }
        #expect(memory.offsets.count == WatchAheadMemory.limit)
        #expect(memory.ahead(for: WatchTitle(name: "T0", tmdb: 1000, kind: "movie")) == 0)
        #expect(memory.ahead(for: WatchTitle(name: "T\(WatchAheadMemory.limit)", tmdb: 1000 + WatchAheadMemory.limit, kind: "movie")) == 1)
    }

    @Test func messagesFromTheServerAreRead() throws {
        let hello = #"{"type":"hello","you":"a","now":5,"room":{"code":"K7PQ2M9X","pass":"p","title":{"name":"X"},"host":"b","locked":false,"started":true,"play":{"playing":true,"position":3,"at":1000},"people":[{"id":"a","name":"A","status":"dancing","joined":1},{"id":"b","name":"B","status":"ready","joined":2,"away":9}],"messages":[]}}"#
        guard case .hello(let you, let room)? = try #require(WatchEvent.read(hello)).event else { Issue.record("no hello"); return }
        #expect(you == "a" && room.seated.map(\.id) == ["b", "a"] && room.people[0].status == .choosing && room.people[1].isAway)
        #expect(try #require(WatchEvent.read(#"{"type":"party"}"#)).event == nil)
        #expect(WatchEvent.read("pong") == nil)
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

}
