import Foundation
import Testing
@testable import TVCore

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

    @Test func roundTrip() throws {
        let document = sample()
        let read = try BackupDocument.decode(document.encoded())
        #expect(read == document)
        #expect(read.summary.subscriptions == 2)
        #expect(read.summary.profiles == 2)
    }

    @Test func neverHoldsSecrets() throws {
        var document = sample()
        document.profiles[0].favorites = [.live(Channel(name: "Room", url: URL(string: "https://live.example/2.flv")!,
                                                         headers: ["Cookie": "SESSDATA=abc", "Authorization": "Bearer x", "Referer": "https://live.example", "X-Auth": "auth-value", "Session-Id": "session-value", "Private-Key": "private-value"]))]
        document.servers = [BackupServer(AListServer(name: "DAV", address: "https://me:pw@dav.example", username: "me", password: "pw",
                                                     folderPassword: "1234", kind: .webdav))]
        let text = String(decoding: try document.encoded(), as: UTF8.self)
        for secret in ["SESSDATA", "Bearer", "pw@", "1234", "password", "secret", "auth-value", "session-value", "private-value"] { #expect(!text.contains(secret), "\(secret) leaked") }
        #expect(text.contains("Referer"))
        let read = try BackupDocument.decode(document.encoded())
        if case .live(let channel) = read.profiles[0].favorites.first { #expect(channel.headers == ["Referer": "https://live.example"]) }
        else { Issue.record("the live favorite didn't restore") }
        #expect(read.servers.first?.server.password == "")
        #expect(read.servers.first?.address == "https://dav.example")
        for key in ["X-Auth", "X-AUTH", "xAuth", "XAuth", "authKey", "JSESSIONID", "X-Bearer", "private_key"] { #expect(BackupScrubber.isSecret(key), "\(key)") }
        for key in ["author", "Author", "coAuthor", "authority"] { #expect(!BackupScrubber.isSecret(key), "\(key)") }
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

    @Test func replacingFromAnOlderBackupKeepsFavoriteSeries() throws {
        let first = library(), second = library()
        let series = FollowedShow(id: 42, name: "繁花").catalogItem
        first.followedTitles.favorite(series)
        var document = sample()
        document.profiles = [first.snapshot(.main, subscriptions: [])]
        let copy = try BackupDocument.decode(document.only([.followed]).encoded())
        _ = second.restore(copy.profiles[0], subscriptions: [], mode: .replace, parts: copy.includedParts)
        #expect(second.followedTitles.contains(series) && second.followedShows.shows.isEmpty)
        let older = try BackupDocument.decode(sample().encoded())
        _ = second.restore(older.profiles[0], subscriptions: [], mode: .replace)
        #expect(second.followedTitles.contains(series))
        document.profiles[0].favoriteShows = []
        _ = second.restore(document.profiles[0], subscriptions: [], mode: .replace)
        #expect(!second.followedTitles.contains(series))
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

    /// A music source already here from the address a backup lists is kept by that address, without
    /// fetching its script again: a backup that left the script out must not report it failed and
    /// have Replace remove the copy already here. One the backup doesn't list is still removed.
    @Test func replaceKeepsMusicSourcesAlreadyHereByAddress() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backup-music-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = UserDefaults(suiteName: "backup." + UUID().uuidString)!
        let lxOrigin = URL(string: "https://lx.example/s.js")!, extensionOrigin = URL(string: "https://ext.example/s.js")!
        let lx = LXSourceLibrary(folder: folder.appending(path: "lx"), defaults: defaults)
        let extensions = MusicExtensionLibrary(folder: folder.appending(path: "ext"), defaults: defaults)
        defaults.set(try JSONEncoder().encode([
            LXSource(id: "kept", info: LXSourceInfo(name: "Kept"), sources: [:], origin: lxOrigin),
            LXSource(id: "unlisted", info: LXSourceInfo(name: "Unlisted"), sources: [:], origin: URL(string: "https://other.example/s.js")!),
        ]), forKey: LXSourceLibrary.defaultsKey)
        defaults.set(try JSONEncoder().encode([
            MusicExtension(id: "kept", name: "Kept", origin: extensionOrigin),
            MusicExtension(id: "unlisted", name: "Unlisted", origin: URL(string: "https://other.example/e.js")!),
        ]), forKey: MusicExtensionLibrary.defaultsKey)

        var document = BackupDocument(device: "test", appVersion: "1.8.71")
        document.musicSources = [BackupScript(name: "Kept", origin: lxOrigin, script: nil)]
        document.musicExtensions = [BackupScript(name: "Kept", origin: extensionOrigin, script: nil)]
        var report = BackupReport()
        await BackupSources.restoreMusic(document, mode: .replace, report: &report, lx: lx, extensions: extensions)
        #expect(lx.sources.map(\.id) == ["kept"])
        #expect(extensions.extensions.map(\.id) == ["kept"])
        #expect(report.failed.isEmpty)
    }

    /// Replace also takes the backup's switch for a music source or extension already here, in both
    /// directions; Merge leaves this device's switch as it is.
    @Test func replaceRestoresMusicSwitchesOfSourcesAlreadyHere() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backup-music-switch-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = UserDefaults(suiteName: "backup." + UUID().uuidString)!
        let lxOrigin = URL(string: "https://lx.example/s.js")!, extensionOrigin = URL(string: "https://ext.example/s.js")!
        let lx = LXSourceLibrary(folder: folder.appending(path: "lx"), defaults: defaults)
        let extensions = MusicExtensionLibrary(folder: folder.appending(path: "ext"), defaults: defaults)
        // On here, off in the backup; and the other way round for the extension.
        defaults.set(try JSONEncoder().encode([
            LXSource(id: "kept", info: LXSourceInfo(name: "Kept"), sources: [:], origin: lxOrigin, enabled: true),
        ]), forKey: LXSourceLibrary.defaultsKey)
        defaults.set(try JSONEncoder().encode([
            MusicExtension(id: "kept", name: "Kept", origin: extensionOrigin, enabled: false),
        ]), forKey: MusicExtensionLibrary.defaultsKey)
        var document = BackupDocument(device: "test", appVersion: "1.8.71")
        document.musicSources = [BackupScript(name: "Kept", origin: lxOrigin, enabled: false, script: nil)]
        document.musicExtensions = [BackupScript(name: "Kept", origin: extensionOrigin, enabled: true, script: nil)]

        var report = BackupReport()
        await BackupSources.restoreMusic(document, mode: .merge, report: &report, lx: lx, extensions: extensions)
        #expect(lx.sources.first?.enabled == true)
        #expect(extensions.extensions.first?.enabled == false)

        await BackupSources.restoreMusic(document, mode: .replace, report: &report, lx: lx, extensions: extensions)
        #expect(lx.sources.first?.enabled == false)
        #expect(extensions.extensions.first?.enabled == true)
        #expect(report.failed.isEmpty)
    }

}
