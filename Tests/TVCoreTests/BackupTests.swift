import Foundation
import Testing
@testable import TVCore

/// A 坚果云 server whose backup folder's parent was never made (#3151): the folder PROPFINDs
/// 409, its parent 404s, and MKCOL makes one level at a time.
private final class Nutstore409Protocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var made: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        // `url.path` drops the trailing slash the folders are asked with; this keeps it.
        let path = url.path(percentEncoded: false)
        let status: Int
        switch request.httpMethod ?? "GET" {
        case "PROPFIND":
            // The folder answers 409 while its parent is missing, 404 once the parent exists,
            // and 207 once the folder itself is made.
            if path.hasSuffix("/Yingxia/") { status = Self.made.contains(path) ? 207 : (Self.made.contains("/dav/备份/") ? 404 : 409) }
            else if path.hasSuffix("/备份/") { status = Self.made.contains(path) ? 207 : 404 }
            else { status = 207 }
        case "MKCOL":
            Self.made.append(path)
            status = 201
        case "PUT": status = 201
        default: status = 200
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Backups (#3020, #3057, #3049): the file's round trip, what older and newer files restore, that secrets stay out, and
/// how Merge and Replace combine a backup with what a device has.
@MainActor struct BackupTests {
    private let origin = URL(string: "https://example.com/sub.json")!

    private func history(_ video: String, at seconds: TimeInterval, position: Double = 30) -> PlaybackHistoryEntry {
        let context = PlaybackHistoryContext(origin: origin, sourceKey: "site", sourceName: "Site", videoID: video, videoName: "Show \(video)",
                                             episodeID: "1", episodeName: "1", episodeFlag: "line")
        return PlaybackHistoryEntry(context: context, position: position, duration: 100, updatedAt: Date(timeIntervalSince1970: seconds))
    }

    private func video(_ id: String) -> FavoriteItem {
        .video(FavoriteVideo(origin: origin, sourceKey: "site", sourceName: "Site", videoID: id, videoName: "Show \(id)", poster: nil,
                             posterHeaders: [:], year: nil))
    }

    private func sample() -> BackupDocument {
        var document = BackupDocument(created: Date(timeIntervalSince1970: 1_800_000_000), device: "Jo的iPhone", appVersion: "1.9.0")
        var main = ProfileBackup(id: Profile.mainID, name: "")
        main.subscriptions = [SubscriptionEntry(address: "https://a.example/sub.json", name: "A"),
                              SubscriptionEntry(address: "https://b.example/sub.json", enabled: false)]
        main.favorites = [video("1"), .live(Channel(name: "CCTV-1", url: URL(string: "https://live.example/1.m3u8")!))]
        main.history = [history("1", at: 100)]
        main.followedShows = [FollowedShow(id: 42, name: "繁花")]
        main.pinnedSources = ["origin|a"]
        main.sourceOrder = ["origin|b", "origin|a"]
        main.sourceOrderOn = true
        main.settings = ["autoPlayNextEpisode": .bool(false), "launchSection": .string("Live")]
        document.profiles = [main, ProfileBackup(id: "kid", name: "孩子")]
        document.settings = ["app.appearance": .string("dark")]
        document.servers = [BackupServer(AListServer(name: "NAS", address: "http://nas.local:5244", username: "me", password: "secret"))]
        document.musicSources = [BackupScript(name: "LX", origin: URL(string: "https://lx.example/s.js"), script: "/* @name LX */")]
        document.bookLists = [BackupBookList(address: URL(string: "https://books.example/list.json")!, name: "书源")]
        document.bookSwitches = ["https://book.example": false]
        return document
    }

    @Test func aBookListAddedFromAFileComesBackFromTheBackup() async throws {
        // #5633: only the list's address was saved; a file's address cannot be downloaded on a new install.
        let folder = FileManager.default.temporaryDirectory.appending(path: "backup-books-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = #"[{"bookSourceUrl":"https://book.example","bookSourceName":"书","searchUrl":"/s?q={{key}}","ruleSearch":{}}]"#
        let address = ImportedFiles.address(named: "书源.json")
        let old = NovelSources(root: folder.appending(path: "old"))
        try old.add(address, data: Data(text.utf8), name: "我的书源")
        try old.add(URL(string: "https://books.example/list.json")!, data: Data(text.utf8))
        var document = BackupDocument(device: "test", appVersion: "1.9.0")
        document.bookLists = BackupSources.bookLists(of: old)
        #expect(document.bookLists.map(\.text) == [text, nil])
        document.bookLists.removeLast()
        let read = try BackupDocument.decode(document.encoded())
        let fresh = NovelSources(root: folder.appending(path: "new"))
        var report = BackupReport()
        await BackupSources.restoreBooks(read, mode: .merge, report: &report, books: fresh)
        #expect(report.sources == 1 && report.failed.isEmpty)
        #expect(fresh.lists.map(\.name) == ["我的书源"] && fresh.sources(in: address).count == 1)
    }

    @Test func subtitleSourcesComeBackFromTheBackup() async throws {
        // #6073: subtitle sources weren't in the backup at all. The app's own travel by key with their switch,
        // added ones with their script; their keys stay in the Keychain.
        let folder = FileManager.default.temporaryDirectory.appending(path: "backup-subtitles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = """
        const subtitleSource = {
            manifest: { schema: 1, id: 'fixture', name: 'Fixture', version: '1', minimumHost: 1,
                        domains: ['fixture.invalid'], credentials: [{ key: 'apiKey', title: 'API Key' }] },
            async search() { return []; },
            async resolve() { throw new SubtitleError('downloadFailed', 'gone'); },
        };
        """
        let old = SubtitleSourceLibrary(folder: folder.appending(path: "old"), credentials: MemorySubtitleCredentials())
        _ = await old.items()
        await old.setEnabled("assrt", true)
        _ = try await old.add(script: script, origin: URL(string: "https://fixture.invalid/s.js"))
        var document = BackupDocument(device: "test", appVersion: "1.9.0")
        document.subtitleSources = await BackupSources.subtitleScripts(of: old)
        #expect(document.subtitleSources?.map(\.key) == ["opensubtitles", "assrt", "fixture"])
        #expect(document.subtitleSources?.map(\.script) == [nil, nil, script])
        let read = try BackupDocument.decode(document.encoded())
        #expect(read.subtitleSources == document.subtitleSources)

        let fresh = SubtitleSourceLibrary(folder: folder.appending(path: "new"), credentials: MemorySubtitleCredentials())
        var report = BackupReport()
        await BackupSources.restoreSubtitleSources(read, mode: .merge, report: &report, library: fresh)
        #expect(report.sources == 1 && report.failed.isEmpty)
        let items = await fresh.items()
        #expect(items.map(\.id) == ["opensubtitles", "assrt", "fixture"])
        #expect(items.map(\.enabled) == [false, true, true])

        // A backup from before subtitle sources were kept leaves this device's alone, even on Replace.
        let older = try BackupDocument.decode(BackupDocument(device: "test", appVersion: "1.8.0").encoded())
        #expect(older.subtitleSources == nil)
        await BackupSources.restoreSubtitleSources(older, mode: .replace, report: &report, library: fresh)
        #expect(await fresh.items().map(\.id) == ["opensubtitles", "assrt", "fixture"])
    }

    @Test func roundTrip() throws {
        let document = sample()
        let read = try BackupDocument.decode(document.encoded())
        #expect(read == document)
        #expect(read.summary.subscriptions == 2)
        #expect(read.summary.profiles == 2)
    }

    @Test func danmakuServersRoundTripAndTokenNote() throws {
        var document = sample()
        document.danmakuServers = ["https://api.dandanplay.net", "https://host.example/SECRET123"]
        let read = try BackupDocument.decode(document.encoded())
        #expect(read.danmakuServers == document.danmakuServers)
        #expect(!DanmakuService.carriesToken("https://api.dandanplay.net"))
        #expect(DanmakuService.carriesToken("https://host.example/SECRET123"))
        #expect(!DanmakuService.carriesToken("https://host.example/api/v2"))
    }

    @Test func neverHoldsSecrets() throws {
        var document = sample()
        document.profiles[0].favorites = [.live(Channel(name: "Room", url: URL(string: "https://live.example/2.flv")!,
                                                         headers: ["Cookie": "SESSDATA=abc", "Authorization": "Bearer x", "Referer": "https://live.example"]))]
        document.servers = [BackupServer(AListServer(name: "DAV", address: "https://me:pw@dav.example", username: "me", password: "pw",
                                                     folderPassword: "1234", kind: .webdav))]
        let text = String(decoding: try document.encoded(), as: UTF8.self)
        for secret in ["SESSDATA", "Bearer", "pw@", "1234", "password", "secret"] { #expect(!text.contains(secret), "\(secret) leaked") }
        #expect(text.contains("Referer"))
        let read = try BackupDocument.decode(document.encoded())
        if case .live(let channel) = read.profiles[0].favorites.first { #expect(channel.headers == ["Referer": "https://live.example"]) }
        else { Issue.record("the live favorite didn't restore") }
        #expect(read.servers.first?.server.password == "")
        #expect(read.servers.first?.address == "https://dav.example")
    }

    /// A newer build's fields and item kinds are skipped; what this build knows still restores.
    @Test func readsNewerDocuments() throws {
        let json = """
        {"format":"yingxia-backup","version":7,"created":0,"device":"TV","appVersion":"9","hologramSettings":{"x":1},
         "profiles":[{"id":"main","name":"","mood":"happy",
           "subscriptions":[{"address":"https://a.example/s.json","name":"A","enabled":true,"color":"red"},{"broken":true}],
           "favorites":[{"hologram":{"_0":1}},{"video":{"_0":{"origin":"https://example.com/sub.json","sourceKey":"site","sourceName":"Site",
             "videoID":"9","videoName":"Nine","posterHeaders":{}}}}]}],
         "servers":[{"name":"N","address":"http://n","root":"/","username":"","kind":"teleport"}]}
        """
        let read = try BackupDocument.decode(Data(json.utf8))
        #expect(read.version == 7)
        #expect(read.profiles.first?.subscriptions == [SubscriptionEntry(address: "https://a.example/s.json", name: "A")])
        #expect(read.profiles.first?.favorites.count == 1)
        #expect(read.servers.isEmpty)
    }

    /// The first version's minimum: what a field never written defaults to.
    @Test func readsOlderDocuments() throws {
        let json = #"{"format":"yingxia-backup","profiles":[{"subscriptions":[{"address":"https://a.example/s.json","name":"","enabled":true}]}]}"#
        let read = try BackupDocument.decode(Data(json.utf8))
        #expect(read.version == 1)
        #expect(read.profiles.first?.id == Profile.mainID)
        #expect(read.profiles.first?.subscriptions.count == 1)
        #expect(read.musicSources.isEmpty)
    }

    @Test func refusesOtherFiles() {
        #expect(throws: BackupError.notABackup) { try BackupDocument.decode(Data(#"{"sites":[],"lives":[]}"#.utf8)) }
        #expect(throws: BackupError.notABackup) { try BackupDocument.decode(Data("not json".utf8)) }
    }

    @Test func mergeKeepsBothAndTheNewerPlace() {
        let local = [history("1", at: 200, position: 50), history("2", at: 100)]
        let backup = [history("1", at: 300, position: 80), history("3", at: 50)]
        let merged = BackupMerge.apply(.merge, local: local, backup: backup, key: \.id, changed: \.updatedAt)
        #expect(merged.map(\.context.videoID) == ["1", "2", "3"])
        #expect(merged[0].position == 80)
        let older = BackupMerge.apply(.merge, local: [history("1", at: 400, position: 10)], backup: backup, key: \.id, changed: \.updatedAt)
        #expect(older[0].position == 10)
        #expect(BackupMerge.apply(.replace, local: local, backup: backup, key: \.id).map(\.position) == [80, 30])
        // Without dates, this device's copy stays.
        let entries = BackupMerge.apply(.merge, local: [SubscriptionEntry(address: "a", name: "Mine")],
                                        backup: [SubscriptionEntry(address: "a", name: "Theirs"), SubscriptionEntry(address: "b")], key: \.address)
        #expect(entries.map(\.name) == ["Mine", ""])
    }

    private func library() -> BackupLibrary {
        let defaults = UserDefaults(suiteName: "backup." + UUID().uuidString)!
        let history = PlaybackHistory(file: FileManager.default.temporaryDirectory.appending(path: "backup-\(UUID().uuidString).json"), defaults: defaults)
        return BackupLibrary(defaults: defaults, playback: defaults, history: history)
    }

    @Test func hiddenHistoryFollowsItsProfileAndBackup() throws {
        let first = library(), second = library()
        first.hiddenHistory.adopt(["origin|source"])
        #expect(second.hiddenHistory.isEmpty)
        let reopened = BackupLibrary(defaults: first.defaults, playback: first.defaults, history: first.history)
        #expect(reopened.hiddenHistory.savedKeys == ["origin|source"])
        var document = BackupDocument(device: "Mac", appVersion: "1")
        document.profiles = [reopened.snapshot(.main, subscriptions: [])]
        let backup = try BackupDocument.decode(document.encoded()).profiles[0]
        _ = second.restore(backup, subscriptions: [], mode: .replace)
        #expect(second.hiddenHistory.savedKeys == first.hiddenHistory.savedKeys)
        second.hiddenHistory.adopt([])
        #expect(!first.hiddenHistory.isEmpty)
    }

    @Test func videoPlaylistsComeBackAndAnOlderBackupLeavesThem() throws {
        let first = library(), second = library()
        let id = try #require(first.videoPlaylists.create(named: "Later", fallback: "List", with: [video("7"), video("8")]))
        var document = BackupDocument(device: "iPhone", appVersion: "1")
        document.profiles = [first.snapshot(.main, subscriptions: [])]
        let backup = try BackupDocument.decode(document.encoded()).profiles[0]
        _ = second.restore(backup, subscriptions: [], mode: .merge)
        #expect(second.videoPlaylists.playlist(id: id)?.items.map(\.key) == [video("7"), video("8")].map(\.key))
        #expect(VideoPlaylists(defaults: second.defaults).playlists == second.videoPlaylists.playlists)
        var older = backup
        older.videoPlaylists = nil
        _ = second.restore(older, subscriptions: [], mode: .replace)
        #expect(second.videoPlaylists.playlists.map(\.id) == [id])
    }

    @Test func restoresIntoALibrary() throws {
        let document = try BackupDocument.decode(sample().encoded())
        let backup = document.profiles[0]

        // An empty device takes everything.
        let fresh = library()
        let list = fresh.restore(backup, subscriptions: [], mode: .merge)
        #expect(list == backup.subscriptions)
        #expect(fresh.favorites.items == backup.favorites)
        #expect(fresh.history.entries.map(\.id) == backup.history.map(\.id))
        #expect(fresh.followedShows.shows.map(\.id) == [42])
        #expect(fresh.order.savedKeys == ["origin|b", "origin|a"])
        #expect(fresh.order.enabled)
        #expect(fresh.defaults.object(forKey: "autoPlayNextEpisode") as? Bool == false)
        #expect(fresh.snapshot(Profile.main, subscriptions: list).favorites == backup.favorites)

        // Merge adds to what a device has and keeps its own settings.
        let used = library()
        used.favorites.toggle(video("7"))
        used.pinned.adopt(["origin|z"])
        used.defaults.set(true, forKey: "autoPlayNextEpisode")
        let mine = [SubscriptionEntry(address: "https://mine.example/s.json")]
        let merged = used.restore(backup, subscriptions: mine, mode: .merge)
        #expect(merged.map(\.address) == ["https://mine.example/s.json", "https://a.example/sub.json", "https://b.example/sub.json"])
        #expect(used.favorites.items.count == 3)
        #expect(used.pinned.savedKeys == ["origin|z", "origin|a"])
        #expect(used.defaults.bool(forKey: "autoPlayNextEpisode"))
        #expect(used.defaults.string(forKey: "launchSection") == "Live")

        // Replace leaves exactly the backup's.
        let replaced = used.restore(backup, subscriptions: merged, mode: .replace)
        #expect(replaced == backup.subscriptions)
        #expect(used.favorites.items == backup.favorites)
        #expect(used.pinned.savedKeys == ["origin|a"])
        #expect(used.defaults.object(forKey: "autoPlayNextEpisode") as? Bool == false)
    }

    /// The viewer's own source groups (#3670) travel in a backup: the file's round trip, a version-1 file without them,
    /// and how Merge and Replace combine them with this device's groups.
    @Test func sourceGroupsRoundTripAndRestore() throws {
        let singles = SourceFolder(id: "g1", name: "Singles", created: Date(timeIntervalSince1970: 100), keys: ["o|a", "o|b"])
        let kids = SourceFolder(id: "g2", name: "Kids", created: Date(timeIntervalSince1970: 200), keys: ["o|c"])
        var document = sample()
        document.profiles[0].sourceGroups = [singles, kids]
        let read = try BackupDocument.decode(document.encoded())
        #expect(read == document)
        #expect(read.version == BackupDocument.currentVersion)
        #expect(BackupDocument.currentVersion >= 2)
        #expect(read.profiles[0].sourceGroups == [singles, kids])
        #expect(read.profiles[1].sourceGroups == nil)

        // A version-1 file has no groups and restores as before, leaving this device's groups alone.
        let old = try BackupDocument.decode(Data(#"{"format":"yingxia-backup","version":1,"profiles":[{"id":"main","pinnedSources":["o|a"]}]}"#.utf8))
        #expect(old.profiles[0].sourceGroups == nil)
        #expect(old.profiles[0].watchNowHidden == nil)
        let kept = library()
        kept.folders.adopt([kids])
        _ = kept.restore(old.profiles[0], subscriptions: [], mode: .replace)
        #expect(kept.folders.folders == [kids])
        #expect(kept.pinned.savedKeys == ["o|a"])

        // An empty device takes them, and its next backup carries them again.
        let fresh = library()
        _ = fresh.restore(read.profiles[0], subscriptions: [], mode: .merge)
        #expect(fresh.folders.folders == [singles, kids])
        #expect(fresh.snapshot(Profile.main, subscriptions: []).sourceGroups == [singles, kids])

        // Merge: the same group (by id, or by name when made apart) gains the backup's sources after its own; a source
        // already in a group here stays there; other groups are added, even one left with no sources (a group is the
        // viewer's own tag and stays until deleted).
        let used = library()
        let mine = SourceFolder(id: "local", name: "Singles", created: Date(timeIntervalSince1970: 50), keys: ["o|z", "o|c"])
        used.folders.adopt([mine])
        var synced = false
        used.folders.onChange = { synced = true }
        _ = used.restore(read.profiles[0], subscriptions: [], mode: .merge)
        #expect(used.folders.folders.map(\.id) == ["local", "g2"])
        #expect(used.folders.folders[0].keys == ["o|z", "o|c", "o|a", "o|b"])
        #expect(used.folders.folders[1].name == "Kids" && used.folders.folders[1].keys.isEmpty)
        #expect(synced)

        // Replace leaves exactly the backup's.
        _ = used.restore(read.profiles[0], subscriptions: [], mode: .replace)
        #expect(used.folders.folders == [singles, kids])
    }

    /// Pinned category chips, each row's order and its hidden chips travel in a backup too: the file's round
    /// trip, an older file without them, and how Merge and Replace combine them with this device's.
    @Test func tabLayoutRoundTripAndRestore() throws {
        var document = sample()
        document.profiles[0].pinnedTabs = [#"["live|a","news"]"#]
        document.profiles[0].tabOrder = [#"["live|a","news"]"#, #"["live|a","sport"]"#]
        document.profiles[0].hiddenTabs = [#"["live|a","sport"]"#]
        let read = try BackupDocument.decode(document.encoded())
        #expect(read == document)
        #expect(read.profiles[1].pinnedTabs == nil && read.profiles[1].tabOrder == nil && read.profiles[1].hiddenTabs == nil)

        // A backup from before they were kept leaves this device's alone, even on Replace.
        let old = try BackupDocument.decode(Data(#"{"format":"yingxia-backup","version":1,"profiles":[{"id":"main"}]}"#.utf8))
        #expect(old.profiles[0].pinnedTabs == nil && old.profiles[0].tabOrder == nil && old.profiles[0].hiddenTabs == nil)
        let kept = library()
        kept.pinnedTabs.adopt([#"["live|b","kids"]"#])
        kept.tabLayout.adoptOrder([#"["live|b","kids"]"#])
        kept.tabLayout.adoptHidden([#"["live|b","kids"]"#])
        _ = kept.restore(old.profiles[0], subscriptions: [], mode: .replace)
        #expect(kept.pinnedTabs.savedKeys == [#"["live|b","kids"]"#])
        #expect(kept.tabLayout.savedOrderKeys == [#"["live|b","kids"]"#])
        #expect(kept.tabLayout.savedHiddenKeys == [#"["live|b","kids"]"#])

        // An empty device takes them, and its next backup carries them again.
        let fresh = library()
        _ = fresh.restore(read.profiles[0], subscriptions: [], mode: .merge)
        #expect(fresh.pinnedTabs.savedKeys == document.profiles[0].pinnedTabs)
        #expect(fresh.tabLayout.savedOrderKeys == document.profiles[0].tabOrder)
        #expect(fresh.tabLayout.savedHiddenKeys == document.profiles[0].hiddenTabs)
        let again = fresh.snapshot(Profile.main, subscriptions: [])
        #expect(again.pinnedTabs == document.profiles[0].pinnedTabs)
        #expect(again.tabOrder == document.profiles[0].tabOrder)
        #expect(again.hiddenTabs == document.profiles[0].hiddenTabs)

        // Merge adds the backup's after this device's; Replace leaves exactly the backup's.
        let used = library()
        used.pinnedTabs.adopt([#"["live|b","kids"]"#])
        used.tabLayout.adoptOrder([#"["live|a","sport"]"#, #"["live|a","news"]"#])
        used.tabLayout.adoptHidden([#"["live|b","kids"]"#])
        _ = used.restore(read.profiles[0], subscriptions: [], mode: .merge)
        #expect(used.pinnedTabs.savedKeys == [#"["live|b","kids"]"#, #"["live|a","news"]"#])
        #expect(used.tabLayout.savedOrderKeys == [#"["live|a","sport"]"#, #"["live|a","news"]"#])
        #expect(used.tabLayout.savedHiddenKeys == [#"["live|b","kids"]"#, #"["live|a","sport"]"#])
        _ = used.restore(read.profiles[0], subscriptions: [], mode: .replace)
        #expect(used.pinnedTabs.savedKeys == document.profiles[0].pinnedTabs)
        #expect(used.tabLayout.savedOrderKeys == document.profiles[0].tabOrder)
        #expect(used.tabLayout.savedHiddenKeys == document.profiles[0].hiddenTabs)
    }

    @Test func subscriptionLists() {
        let items = [SubscriptionList.Item(name: "饭太硬", address: "http://饭太硬.com/tv"),
                     SubscriptionList.Item(name: "", address: "https://a.example/s.json"),
                     SubscriptionList.Item(name: "A, B", address: "https://b.example/s.json")]
        let text = SubscriptionList.text(items)
        #expect(text == "饭太硬,http://饭太硬.com/tv\nhttps://a.example/s.json\nA  B,https://b.example/s.json\n")
        #expect(SubscriptionList.parse(text).map(\.address) == items.map(\.address))
        let pasted = """
        # my lists
        肟猫：https://c.example/x.json
        Box https://d.example/y.json 备用
        e.example/z.json
        just words
        https://a.example/s.json
        https://a.example/s.json
        """
        #expect(SubscriptionList.parse(pasted) == [SubscriptionList.Item(name: "肟猫", address: "https://c.example/x.json"),
                                                   SubscriptionList.Item(name: "Box", address: "https://d.example/y.json"),
                                                   SubscriptionList.Item(name: "", address: "e.example/z.json"),
                                                   SubscriptionList.Item(name: "", address: "https://a.example/s.json")])
    }

    @Test func fileNames() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let name = BackupFileName.remote(date: date, device: "Jo的 iPhone (2)")
        #expect(name == "Yingxia-20270115T080000Z-Jo的-iPhone-2.json")
        let parsed = try #require(BackupFileName.parse(name))
        #expect(parsed.date == date)
        #expect(parsed.device == "Jo的-iPhone-2")
        #expect(BackupFileName.parse("Yingxia-20270115T080000Z.json")?.device == "")
        #expect(BackupFileName.parse("notes.json") == nil)
        #expect(BackupFileName.export(date: date, timeZone: TimeZone(identifier: "Asia/Shanghai")!) == "Yingxia-Backup-2027-01-15.json")
    }

    @Test func automaticBackupIsDailyAndWaitsAfterAFailure() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!AutomaticBackup.isDue(enabled: false, lastSuccess: nil, lastFailure: nil, now: now))
        #expect(AutomaticBackup.isDue(enabled: true, lastSuccess: nil, lastFailure: nil, now: now))
        #expect(!AutomaticBackup.isDue(enabled: true, lastSuccess: now.addingTimeInterval(-3600), lastFailure: nil, now: now))
        #expect(AutomaticBackup.isDue(enabled: true, lastSuccess: now.addingTimeInterval(-23 * 3600), lastFailure: nil, now: now))
        #expect(!AutomaticBackup.isDue(enabled: true, lastSuccess: nil, lastFailure: now.addingTimeInterval(-600), now: now))
        #expect(AutomaticBackup.isDue(enabled: true, lastSuccess: nil, lastFailure: now.addingTimeInterval(-7200), now: now))
        // A clock set back doesn't stop backups for good.
        #expect(AutomaticBackup.isDue(enabled: true, lastSuccess: now.addingTimeInterval(86400 * 30), lastFailure: nil, now: now))
    }

    @Test func webDAVAddresses() {
        let server = WebDAVBackupServer(address: " https://dav.jianguoyun.com/dav ", username: "me@example.com")
        #expect(server.folder?.absoluteString == "https://dav.jianguoyun.com/dav/Yingxia/")
        #expect(server.title == "me@example.com · dav.jianguoyun.com")
        #expect(WebDAVBackupServer(address: "ftp://x", username: "").base == nil)
        #expect(WebDAVBackupServer(address: "http://u:p@127.0.0.1:8899", username: "").folder?.absoluteString == "http://127.0.0.1:8899/Yingxia/")
    }

    /// The folder's parent was never made, so the first PROPFIND answers 409 (#3151): the upload
    /// makes the missing ancestors and succeeds instead of failing with a bare HTTP 409.
    @Test func webDAVMissingParent409MakesAncestors() async throws {
        Nutstore409Protocol.made = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Nutstore409Protocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let server = WebDAVBackupServer(address: "https://dav.jianguoyun.com/dav/备份/", username: "me@example.com")
        let client = WebDAVBackupClient(server: server, password: "app-password", session: session)
        try await client.upload(Data("backup".utf8), name: "backup.json")
        #expect(Nutstore409Protocol.made == ["/dav/备份/", "/dav/备份/Yingxia/"])
    }

    /// Against a real server: `TVBOX_WEBDAV_BACKUP_URL=http://127.0.0.1:8899/ TVBOX_WEBDAV_BACKUP_USER=u TVBOX_WEBDAV_BACKUP_PASSWORD=p
    /// swift test --filter BackupTests` (for example wsgidav, with Basic or Digest). Only a test server: it deletes every
    /// backup in its Yingxia folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_WEBDAV_BACKUP_URL"] != nil))
    func webDAVServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let server = WebDAVBackupServer(address: environment["TVBOX_WEBDAV_BACKUP_URL"]!, username: environment["TVBOX_WEBDAV_BACKUP_USER"] ?? "")
        let client = WebDAVBackupClient(server: server, password: environment["TVBOX_WEBDAV_BACKUP_PASSWORD"] ?? "")
        try await client.check()
        for backup in try await client.list() { try await client.delete(backup.name) }
        let data = try sample().encoded()
        let start = Date().addingTimeInterval(-86400 * 400)
        for day in 0..<12 {
            try await client.upload(data, name: BackupFileName.remote(date: start.addingTimeInterval(Double(day) * 86400), device: "Test"))
        }
        let list = try await client.list()
        #expect(list.count == WebDAVBackupClient.kept)
        #expect(list.first?.date ?? .distantPast > list.last?.date ?? .distantFuture)
        #expect(try await client.download(list[0].name) == data)
        for backup in list { try await client.delete(backup.name) }
        #expect(try await client.list().isEmpty)
        if !server.username.isEmpty {
            let wrong = WebDAVBackupClient(server: server, password: "wrong")
            await #expect(throws: WebDAVBackupError.unauthorized) { try await wrong.check() }
        }
        let down = WebDAVBackupClient(server: WebDAVBackupServer(address: "http://127.0.0.1:9", username: ""), password: "")
        await #expect(throws: WebDAVBackupError.unreachable("127.0.0.1")) { try await down.check() }
    }

    /// The bookshelf and comics travel with where reading stopped (#2165), never with a source's session; Merge keeps the
    /// place read last, Replace makes the shelf the backup's.
    @Test func shelvesKeepTheLatestPlace() throws {
        let early = Date(timeIntervalSince1970: 1_800_000_000), late = early.addingTimeInterval(3600)
        var document = sample()
        document.bookShelf = BackupShelves.books([syncBook(1, chapter: 300, updated: late), syncBook(2, chapter: 5, updated: early)])
        document.comicFavorites = BackupShelves.comics([MangaLibrary.Favorite(comic: syncComic(1), added: early)])
        document.comicHistory = BackupShelves.comics([syncProgress(1, chapter: 40, at: late)])
        let text = String(decoding: try document.encoded(), as: UTF8.self)
        #expect(!text.contains("s3cr3t"))
        let read = try BackupDocument.decode(document.encoded())
        #expect(read.bookShelf.map(\.chapterIndex) == [300, 5])
        #expect(read.bookShelf.first?.position == 0.42)
        #expect(read.summary.books == 2 && read.summary.comics == 1)

        // This device read book 1 less far but book 2 further, and has a book 3 the backup doesn't.
        let here = [syncBook(1, chapter: 100, updated: early), syncBook(2, chapter: 50, updated: late), syncBook(3, updated: early)]
        let merged = BackupShelves.books(here, read.bookShelf, mode: .merge)
        #expect(Dictionary(uniqueKeysWithValues: merged.shelf.map { ($0.id, $0.chapterIndex) })
                == [here[0].id: 300, here[1].id: 50, here[2].id: 10])
        #expect(merged.shelf.first(where: { $0.id == here[0].id })?.book.variables == here[0].book.variables, "this device's session stays")
        #expect(merged.removed.isEmpty)
        let replaced = BackupShelves.books(here, read.bookShelf, mode: .replace)
        #expect(Set(replaced.shelf.map(\.id)) == Set(read.bookShelf.map(\.id)))
        #expect(replaced.removed.map(\.id) == [here[2].id])

        let history = BackupShelves.comics([syncProgress(1, chapter: 60, at: early), syncProgress(2, chapter: 3, at: early)], read.comicHistory, mode: .merge)
        #expect(history.map(\.chapterIndex) == [40, 3])
        #expect(BackupShelves.comics([MangaLibrary.Favorite](), read.comicFavorites, mode: .replace).count == 1)
    }

    /// A backup from before `settingsKeys` (#6342) held a shorter list: Replace clears only the keys it could have held
    /// and leaves a key added since as this device has it. A backup with `settingsKeys` clears what it covered.
    @Test func replaceLeavesKeysAnOlderBackupNeverHad() throws {
        let keys: [String: BackupValue.Kind] = ["old.flag": .bool, "new.speed": .double, "new.style": .string]
        let defaults = UserDefaults(suiteName: "backup." + UUID().uuidString)!
        defaults.set(true, forKey: "old.flag"); defaults.set(1.5, forKey: "new.speed"); defaults.set("classic", forKey: "new.style")
        // An older backup of a device where nothing was changed: no values, and no `settingsKeys`.
        let older = try BackupDocument.decode(Data(#"{"format":"yingxia-backup","version":3,"settings":{}}"#.utf8))
        #expect(older.settingsKeys == nil)
        BackupSettings.write(older.settings, to: defaults, keys: keys, mode: .replace, covered: older.settingsKeys.map(Set.init) ?? ["old.flag"])
        #expect(defaults.object(forKey: "old.flag") == nil)
        #expect(defaults.double(forKey: "new.speed") == 1.5)
        #expect(defaults.string(forKey: "new.style") == "classic")

        // A newer backup covered every key: Replace takes exactly its values, through the file.
        var newer = BackupDocument(device: "test", appVersion: "1.8.51")
        newer.settings = ["new.speed": .double(2)]
        newer.settingsKeys = keys.keys.sorted()
        let read = try BackupDocument.decode(newer.encoded())
        #expect(read.settingsKeys == ["new.speed", "new.style", "old.flag"])
        BackupSettings.write(read.settings, to: defaults, keys: keys, mode: .replace, covered: read.settingsKeys.map(Set.init) ?? [])
        #expect(defaults.double(forKey: "new.speed") == 2)
        #expect(defaults.object(forKey: "new.style") == nil)

        // A value of the wrong kind (a damaged file) is skipped: the device keeps its own.
        defaults.set("classic", forKey: "new.style")
        BackupSettings.write(["new.style": .bool(true)], to: defaults, keys: keys, mode: .replace, covered: Set(keys.keys))
        #expect(defaults.string(forKey: "new.style") == "classic")
    }

    /// The next-episode precache settings joined each profile's list in #6342: an older profile backup leaves them as
    /// this device has them on Replace; one made now carries them.
    @Test func anOlderProfileBackupLeavesThePrecacheSettings() throws {
        var older = try BackupDocument.decode(sample().encoded()).profiles[0]
        older.settingsKeys = nil
        older.settings = older.settings.filter { BackupSettings.legacyProfileKeys.contains($0.key) }
        let used = library()
        used.defaults.set(false, forKey: "precacheNextEpisode")
        used.defaults.set(200, forKey: "precacheNextMegabytes")
        _ = used.restore(older, subscriptions: [], mode: .replace)
        #expect(used.defaults.object(forKey: "precacheNextEpisode") as? Bool == false)
        #expect(used.defaults.integer(forKey: "precacheNextMegabytes") == 200)

        let source = library()
        source.defaults.set(false, forKey: "precacheNextEpisode")
        let current = try BackupDocument.decode({ var d = BackupDocument(device: "test", appVersion: "1.8.51")
            d.profiles = [source.snapshot(Profile.main, subscriptions: [])]; return d }().encoded()).profiles[0]
        #expect(current.settingsKeys?.contains("precacheNextProgress") == true)
        let other = library()
        other.defaults.set(50, forKey: "precacheNextProgress")
        _ = other.restore(current, subscriptions: [], mode: .replace)
        #expect(other.defaults.object(forKey: "precacheNextEpisode") as? Bool == false)
        #expect(other.defaults.object(forKey: "precacheNextProgress") == nil)
    }
}
