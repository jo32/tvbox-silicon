import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://subscription.example/tv.json")!
private let moved = URL(string: "https://moved.example/tv.json")!
private func source(_ key: String) -> Site {
    Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}
private let sections = ["continueWatching", "pinnedSources", "recommendations", "favorites", "liveTV"]

@Test func rowOrderKeepsSavedOrderAndPlacesNewSectionsByDefault() {
    #expect(RowOrder.arrange([], defaults: sections) == sections)
    // A section new in an update goes after the default row before it.
    #expect(RowOrder.arrange(["favorites", "continueWatching", "liveTV"], defaults: sections)
            == ["favorites", "continueWatching", "pinnedSources", "recommendations", "liveTV"])
    // A first default row missing goes first; unknown rows and repeats are dropped unless kept.
    #expect(RowOrder.arrange(["liveTV", "gone", "liveTV"], defaults: ["a", "liveTV"]) == ["a", "liveTV"])
    #expect(RowOrder.arrange(["source:x", "liveTV"], defaults: ["liveTV"], keeps: { $0.hasPrefix("source:") }) == ["source:x", "liveTV"])
}

@Test func rowOrderMovesAsAListDragDoes() {
    let rows = ["a", "b", "c", "d"]
    #expect(RowOrder.move(rows, fromOffsets: [0], toOffset: 3) == ["b", "c", "a", "d"])
    #expect(RowOrder.move(rows, fromOffsets: [3], toOffset: 0) == ["d", "a", "b", "c"])
    #expect(RowOrder.move(rows, fromOffsets: [1, 2], toOffset: 4) == ["a", "d", "b", "c"])
    #expect(RowOrder.step(rows, "b", by: -1) == ["b", "a", "c", "d"])
    #expect(RowOrder.step(rows, "d", by: 1) == rows)
}

@Test @MainActor func watchNowLayoutAddsSourceRowsPerProfileDefaults() throws {
    let suite = "watchnow." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = WatchNowLayout(defaults: defaults)
    var changes = 0
    layout.onChange = { changes += 1 }
    let a = source("a"), b = source("b")
    layout.toggle(a, origin: origin, sections: sections)
    layout.toggle(b, origin: origin, sections: sections)
    let rowA = WatchNowLayout.row(a, origin: origin), rowB = WatchNowLayout.row(b, origin: origin)
    #expect(layout.rows(sections: sections) == sections + [rowA, rowB])
    #expect(layout.contains(a, origin: origin) && !layout.contains(a, origin: moved))
    layout.reorder(RowOrder.move(layout.rows(sections: sections), fromOffsets: [6], toOffset: 0))
    #expect(layout.rows(sections: sections).first == rowB)
    #expect(WatchNowLayout(defaults: defaults).sourceRows == [rowB, rowA])
    layout.toggle(b, origin: origin, sections: sections)
    #expect(layout.sourceRows == [rowA])
    layout.moveOrigin(from: origin, to: moved)
    #expect(layout.contains(a, origin: moved))
    #expect(changes == 5)
    layout.adopt(layout.savedKeys)
    #expect(changes == 5)
}

@Test func musicVideoParsesQQAnswers() throws {
    func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
    #expect(MusicVideoFinder.songVideoID(try json(#"{"songinfo":{"code":0,"data":{"track_info":{"mv":{"id":293791,"vid":"w0026q7f01a"}}}}}"#)) == "w0026q7f01a")
    #expect(MusicVideoFinder.songVideoID(try json(#"{"songinfo":{"code":0,"data":{"track_info":{"mv":{"id":0,"vid":""}}}}}"#)) == nil)

    let search = try json(#"""
    {"req":{"code":0,"data":{"body":{"item_song":[
      {"mid":"x1","title":"晴天 (Live)","singer":[{"name":"周杰伦"}],"interval":300,"mv":{"vid":"live"}},
      {"mid":"x2","title":"晴天","singer":[{"name":"别人"}],"interval":269,"mv":{"vid":"cover"}},
      {"mid":"x3","title":"晴天","singer":[{"name":"周杰伦"}],"interval":269,"mv":{"vid":""}},
      {"mid":"x4","title":"晴天","singer":[{"name":"周杰伦"}],"interval":269,"mv":{"vid":"right"}}]}}}}
    """#)
    let track = MusicTrack(platform: .netease, songID: "186016", title: "晴天", artists: ["周杰伦"], duration: 269)
    #expect(MusicVideoFinder.searchVideoID(search, for: track) == "right")

    let urls = try json(#"""
    {"mv":{"code":0,"data":{"v1":{"mp4":[
      {"code":2000,"filetype":0,"freeflow_url":[]},
      {"code":0,"filetype":10,"freeflow_url":["https://mv.example/360.mp4"]},
      {"code":0,"filetype":30,"freeflow_url":["https://mv.example/720.mp4"]},
      {"code":1000,"filetype":40,"freeflow_url":[]}]}}}}
    """#)
    #expect(MusicVideoFinder.video(urls, vid: "v1") == MusicVideo(url: URL(string: "https://mv.example/720.mp4")!, quality: "720p"))
    #expect(MusicVideoFinder.video(urls, vid: "other") == nil)
}

/// A lookup that failed is asked again; only "this song has no video" is remembered for the hour.
@Test func musicVideoRemembersOnlyRealAnswers() async throws {
    final class Script: @unchecked Sendable { var asked = 0; var fails = true; var refuses = false; var sourceFails = false }
    let script = Script()
    let finder = MusicVideoFinder(transport: ScriptedTransport { _ in
        script.asked += 1
        if script.fails { throw URLError(.timedOut) }
        return Data((script.refuses ? #"{"req":{"code":2001}}"# : #"{"req":{"code":0,"data":{"body":{"item_song":[]}}}}"#).utf8)
    }, fromSource: { _ in
        if script.sourceFails { throw URLError(.notConnectedToInternet) }
        return nil
    })
    let track = MusicTrack(platform: .netease, songID: "186016", title: "晴天", artists: ["周杰伦"], duration: 269)
    // The network failed, QQ refused the request, the listener's source failed: each time it is asked again.
    #expect(await finder.video(for: track) == nil && script.asked == 1)
    script.fails = false; script.refuses = true
    #expect(await finder.video(for: track) == nil && script.asked == 2)
    script.refuses = false; script.sourceFails = true
    #expect(await finder.video(for: track) == nil && script.asked == 3)
    #expect(await finder.known(track) == nil)
    // Everyone answered, and there is none.
    script.sourceFails = false
    #expect(await finder.video(for: track) == nil && script.asked == 4)
    #expect(await finder.video(for: track) == nil && script.asked == 4)
}

@Test @MainActor func watchNowLayoutTravelsInBackups() throws {
    func library() -> BackupLibrary {
        let defaults = UserDefaults(suiteName: "watchNowBackup." + UUID().uuidString)!
        let history = PlaybackHistory(file: FileManager.default.temporaryDirectory.appending(path: "wn-\(UUID().uuidString).json"), defaults: defaults)
        return BackupLibrary(defaults: defaults, playback: defaults, history: history)
    }
    var backup = ProfileBackup(id: Profile.mainID, name: "")
    let a = WatchNowLayout.row(source("a"), origin: origin)
    let b = WatchNowLayout.row(source("b"), origin: origin)
    backup.watchNowRows = [a, "favorites", "liveTV"]
    let decoded = try JSONDecoder().decode(ProfileBackup.self, from: JSONEncoder().encode(backup))
    #expect(decoded.watchNowRows == backup.watchNowRows)
    // Older backups have none.
    #expect(try JSONDecoder().decode(ProfileBackup.self, from: Data(#"{"id":"main"}"#.utf8)).watchNowRows.isEmpty)

    let fresh = library()
    _ = fresh.restore(decoded, subscriptions: [], mode: .merge)
    #expect(fresh.watchNow.savedKeys == backup.watchNowRows)
    // A merge keeps an arrangement this device already has; Replace takes the backup's.
    let used = library()
    used.watchNow.adopt(["liveTV", b])
    _ = used.restore(decoded, subscriptions: [], mode: .merge)
    #expect(used.watchNow.savedKeys == ["liveTV", b])
    _ = used.restore(decoded, subscriptions: [], mode: .replace)
    #expect(used.watchNow.savedKeys == backup.watchNowRows)
    #expect(fresh.snapshot(Profile(id: Profile.mainID, name: ""), subscriptions: []).watchNowRows == backup.watchNowRows)
}

/// Watch Now's section switches were one app-wide setting each (`homeShows.<section>`); now each profile keeps its own.
/// The first read in a profile copies the app-wide values, so every existing profile opens as it looked.
@Test @MainActor func watchNowSwitchesMoveIntoEveryProfile() throws {
    let app = UserDefaults(suiteName: "watchNowSwitches.app." + UUID().uuidString)!
    app.set(false, forKey: "homeShows.liveTV")
    app.set(false, forKey: "homeShows.upNext")
    app.set(true, forKey: "homeShows.favorites")
    let kid = UserDefaults(suiteName: "watchNowSwitches.kid." + UUID().uuidString)!

    // The main profile keeps its settings in the app's own defaults; another profile in its own.
    let main = WatchNowLayout(defaults: app)
    let other = WatchNowLayout(defaults: kid, legacy: app)
    for layout in [main, other] {
        #expect(layout.hiddenSections == ["liveTV", "upNext"])
        #expect(!layout.shows("liveTV") && !layout.shows("upNext"))
        #expect(layout.shows("favorites") && layout.shows("continueWatching"))
    }

    // From then on they are apart: one profile's change leaves the other, and a later read, as they were.
    other.setShows("liveTV", true)
    other.setShows("favorites", false)
    #expect(other.hiddenSections == ["favorites", "upNext"])
    #expect(!main.shows("liveTV"))
    #expect(WatchNowLayout(defaults: kid, legacy: app).hiddenSections == ["favorites", "upNext"])
    #expect(WatchNowLayout(defaults: app).hiddenSections == ["liveTV", "upNext"])
    // The app-wide values stay for profiles not opened yet.
    #expect(app.object(forKey: "homeShows.liveTV") as? Bool == false)

    // A profile with no app-wide switches off shows everything.
    let clean = WatchNowLayout(defaults: UserDefaults(suiteName: "watchNowSwitches.clean." + UUID().uuidString)!,
                               legacy: UserDefaults(suiteName: "watchNowSwitches.none." + UUID().uuidString)!)
    #expect(clean.hiddenSections.isEmpty)

    // Backups carry them; Replace takes the backup's, Merge keeps this device's, an older backup changes nothing.
    let history = PlaybackHistory(file: FileManager.default.temporaryDirectory.appending(path: "wns-\(UUID().uuidString).json"), defaults: kid)
    let library = BackupLibrary(defaults: kid, playback: kid, history: history, legacy: app)
    let snapshot = library.snapshot(Profile(id: "kid", name: "Kid"), subscriptions: [])
    #expect(snapshot.watchNowHidden == ["favorites", "upNext"])
    let decoded = try JSONDecoder().decode(ProfileBackup.self, from: JSONEncoder().encode(snapshot))
    #expect(decoded.watchNowHidden == ["favorites", "upNext"])
    var backup = decoded
    backup.watchNowHidden = ["recommendations"]
    _ = library.restore(backup, subscriptions: [], mode: .merge)
    #expect(library.watchNow.hiddenSections == ["favorites", "upNext"])
    _ = library.restore(backup, subscriptions: [], mode: .replace)
    #expect(library.watchNow.hiddenSections == ["recommendations"])
    backup.watchNowHidden = nil
    _ = library.restore(backup, subscriptions: [], mode: .replace)
    #expect(library.watchNow.hiddenSections == ["recommendations"])
}

@Test @MainActor func watchNowLayoutKeepsCustomRowsInOrder() throws {
    let suite = "watchnow.custom." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = WatchNowLayout(defaults: defaults)
    let a = source("a")
    let category = WatchNowLayout.customRow(a, origin: origin, kind: .category, value: "movie", title: "Movies | 电影")
    let series = WatchNowLayout.customRow(a, origin: origin, kind: .category, value: "series", title: "Series")
    let search = WatchNowLayout.customRow(a, origin: origin, kind: .search, value: "Some Name", title: "Some Name")
    #expect(WatchNowLayout.parseCustom(category)?.title == "Movies | 电影")
    #expect(WatchNowLayout.parseCustom(search) == nil)
    #expect(WatchNowLayout.parseCustom("custom:not json") == nil)
    // Added after the sections, repeats skipped, and kept through a reorder and a subscription move.
    #expect(layout.addCustom([category, series, search, category, "custom:bad"], sections: sections) == 2)
    #expect(layout.rows(sections: sections) == sections + [category, series])
    #expect(layout.addCustom([category], sections: sections) == 0)
    layout.reorder(RowOrder.move(layout.rows(sections: sections), fromOffsets: [6], toOffset: 0))
    #expect(layout.rows(sections: sections).first == series)
    #expect(WatchNowLayout(defaults: defaults).customRows == [series, category])
    layout.moveOrigin(from: origin, to: moved)
    let movedSeries = try #require(WatchNowLayout.parseCustom(layout.customRows[0]))
    #expect(!movedSeries.origin.contains(moved.absoluteString))
    #expect(movedSeries.sourceRow == WatchNowLayout.row(a, origin: moved))
    layout.remove(layout.customRows[0])
    #expect(layout.customRows.count == 1)
}

@Test @MainActor func watchNowCategoryRequestsAndAnswersBelongToOneProfile() async throws {
    let first = WatchNowLayout(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    let second = WatchNowLayout(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    let (stream, answer) = AsyncStream.makeStream(of: [Video].self)
    first.categoryRows.load("same", force: false, context: "") {
        for await videos in stream { return videos }
        return []
    }
    first.categoryRows.close()
    second.categoryRows.load("same", force: false, context: "") { [Video(id: "new", name: "New")] }
    answer.yield([Video(id: "old", name: "Old")])
    answer.finish()
    let end = ContinuousClock.now + .seconds(5)
    while second.categoryRows.rows.isEmpty, ContinuousClock.now < end { await Task.yield() }
    #expect(first.categoryRows.rows.isEmpty)
    #expect(second.categoryRows.rows["same"]?.videos.first?.id == "new")
}

@Test @MainActor func watchNowMigratesSignedAddressesInBackupsAndSync() throws {
    let url = URL(string: "https://user:password@example.org/list?token=secret")!
    let legacy = "custom:" + String(decoding: try JSONEncoder().encode([url.absoluteString, "s", "category", "1", "Movies"]), as: UTF8.self)
    let oldSource = "source:" + EpisodeSkipSettings.scope(origin: url, source: "s", video: "")
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    defaults.set([legacy, oldSource], forKey: WatchNowLayout.key)
    let layout = WatchNowLayout(defaults: defaults)
    let site = source("s")
    #expect(layout.contains(site, origin: url))
    #expect(layout.customRows == [WatchNowLayout.customRow(site, origin: url, kind: .category, value: "1", title: "Movies")])
    #expect(!layout.savedKeys.joined().contains("secret"))
    var backup = ProfileBackup(id: "main", name: "")
    backup.watchNowRows = [legacy, oldSource]
    let restored = try JSONDecoder().decode(ProfileBackup.self, from: JSONEncoder().encode(backup))
    #expect(restored.watchNowRows == layout.savedKeys)
    let exported = String(decoding: try JSONEncoder().encode(restored.only([.sourceSettings])), as: UTF8.self)
    #expect(!exported.contains("password") && !exported.contains("secret"))
    let cloud = SourceSyncCloud(), device = SourceSyncDevice(cloud)
    defer { device.clean() }
    var ledger = CloudSyncLedger<Int>()
    ledger.records[legacy] = .init(value: 0, stamp: Date())
    ledger.records[oldSource] = .init(value: nil, stamp: Date())
    cloud.values["sync.watchNowLayout"] = CloudSync.encode(ledger)
    device.sync.register("watchNowLayout", migrateID: WatchNowLayout.migratedID, current: { CloudSync.ranks(layout.savedKeys) },
                         apply: { layout.adopt(CloudSync.ordered($0)) })
    device.sync.flush()
    let data = try #require(cloud.values["sync.watchNowLayout"])
    let sent = try #require(CloudSync.decode(CloudSyncLedger<Int>.self, from: data))
    #expect(!sent.records.keys.joined().contains("password"))
    #expect(!sent.records.keys.joined().contains("secret"))
}

@Test @MainActor func watchNowMatchesRenamedCategoriesInSavedOrder() throws {
    let layout = WatchNowLayout(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    let site = source("a")
    let old = WatchNowLayout.customRow(site, origin: origin, kind: .category, value: "1", title: "Old")
    let new = WatchNowLayout.customRow(site, origin: origin, kind: .category, value: "1", title: "New")
    layout.adopt([old, "favorites", new])
    #expect(layout.savedKeys == [old, "favorites"])
    #expect(layout.containsCustom(new))
    #expect(layout.addCustom([new], sections: []) == 0)
    layout.refreshTitles([Category(id: "1", name: "New")], site: site, origin: origin)
    #expect(layout.savedKeys == [new, "favorites"])
    layout.remove(old)
    #expect(layout.customRows.isEmpty)
}

@Test @MainActor func watchNowSeparatesOpeningFilters() {
    let client = CatalogClient(site: source("s"), origin: origin, jarURL: nil)
    func key(_ initial: String) -> String {
        let filter = CategoryFilter(key: "sort", name: "Sort", options: [], initial: initial)
        return WatchNowRows.key(category: Category(id: "1", name: "Movies", filters: [filter]), client: client)
    }
    #expect(key("latest") != key("popular"))
}

/// #8686: a row removed here came back while another device ran a build that names rows the old way.
@Test @MainActor func aRemovedWatchNowRowStaysRemovedBesideAnOlderBuild() throws {
    func old(_ key: String) -> String { "source:" + EpisodeSkipSettings.scope(origin: origin, source: key, video: "") }
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), pad = SourceSyncDevice(cloud), updated = SourceSyncDevice(cloud)
    defer { phone.clean(); pad.clean(); updated.clean() }
    let layout = WatchNowLayout(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    phone.sync.register("watchNowLayout", migrateID: WatchNowLayout.migratedID, current: { CloudSync.ranks(layout.savedKeys) },
                        apply: { layout.adopt(CloudSync.ordered($0)) })
    // The other device keeps the rows as an older build does: plain names, no migration.
    final class Rows { var rows: [String] = [] }
    let older = Rows()
    older.rows = [old("a"), old("b")]
    pad.sync.register("watchNowLayout", current: { CloudSync.ranks(older.rows) }, apply: { older.rows = CloudSync.ordered($0) })
    var now = Date()
    func trade() { for device in [pad, phone, pad, phone] { now += 10; device.sync.flush(["sync.watchNowLayout"], now: now) } }
    trade()
    #expect(Set(layout.savedKeys) == [WatchNowLayout.row(source("a"), origin: origin), WatchNowLayout.row(source("b"), origin: origin)])
    layout.remove(WatchNowLayout.row(source("a"), origin: origin))
    trade()
    // Moving the row there makes it newer than the removal.
    older.rows = older.rows.filter { $0 != old("a") } + [old("a")]
    trade()
    #expect(layout.savedKeys == [WatchNowLayout.row(source("b"), origin: origin)])

    // With nothing changed, the two builds stop sending their names back and forth.
    trade()
    now += 10; pad.sync.flush(["sync.watchNowLayout"], now: now)
    let sent = cloud.values["sync.watchNowLayout"].flatMap { CloudSync.decode(CloudSyncLedger<Int>.self, from: $0) }
    now += 10; phone.sync.flush(["sync.watchNowLayout"], now: now)
    #expect(cloud.values["sync.watchNowLayout"].flatMap { CloudSync.decode(CloudSyncLedger<Int>.self, from: $0) } == sent)

    // The other device updates too: the row leaves it instead of coming back everywhere.
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    defaults.set(older.rows, forKey: WatchNowLayout.key)
    let newer = WatchNowLayout(defaults: defaults)
    let ledger = pad.folder.appending(path: "icloud-sync/watchNowLayout.json")
    try FileManager.default.createDirectory(at: updated.folder.appending(path: "icloud-sync"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: ledger, to: updated.folder.appending(path: "icloud-sync/watchNowLayout.json"))
    updated.sync.register("watchNowLayout", migrateID: WatchNowLayout.migratedID, current: { CloudSync.ranks(newer.savedKeys) },
                          apply: { newer.adopt(CloudSync.ordered($0)) })
    for device in [updated, phone] { now += 10; device.sync.flush(["sync.watchNowLayout"], now: now) }
    #expect(newer.savedKeys == [WatchNowLayout.row(source("b"), origin: origin)])
    #expect(layout.savedKeys == newer.savedKeys)

    // Added again, it stays.
    layout.toggle(source("a"), origin: origin, sections: [])
    for device in [phone, updated, phone] { now += 10; device.sync.flush(["sync.watchNowLayout"], now: now) }
    #expect(layout.savedKeys.count == 2 && newer.savedKeys.count == 2)
}

/// Drawing Watch Now worked out the row of every source in the subscription, even with none added.
@Test func onlyAddedSourcesAreLookedUpForWatchNow() {
    func source(_ key: String) -> Site { Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)]) }
    let origin = URL(string: "https://example.com/tv.json")!
    let sites = ["a", "b", "c"].map(source)
    var asked = 0
    func all() -> [Site] { asked += 1; return sites }
    #expect(WatchNowLayout.sites(for: ["recommendations", "upNext"], among: all(), origin: origin).isEmpty)
    #expect(asked == 0)
    let row = WatchNowLayout.row(sites[1], origin: origin)
    let custom = WatchNowLayout.CustomRow(origin: origin.absoluteString, sourceKey: "c", kind: .category, value: "1", title: "Films")
    let found = WatchNowLayout.sites(for: ["upNext", row, WatchNowLayout.customRow(custom)], among: all(), origin: origin)
    #expect(found.mapValues(\.key) == [row: "b", custom.sourceRow: "c"])
    // The same key in another subscription isn't this source.
    let other = WatchNowLayout.row(sites[0], origin: URL(string: "https://other.example/tv.json")!)
    #expect(WatchNowLayout.sites(for: [other], among: all(), origin: origin)[other] == nil)
}

/// Bounded wait for an off-main-thread disk write or a background load in these tests.
private func settle(_ check: @MainActor () -> Bool) async {
    let end = ContinuousClock.now + .seconds(5)
    while await !check(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
}

/// #8845: a row kept on disk opens on a new layout before the source answers; a fresh copy skips the network, a
/// forced refresh replaces and rewrites it, and another profile does not see it.
@Test @MainActor func watchNowRowsComeBackFromDiskBeforeTheSourceAnswers() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let answers = AnswerCache(media: MediaCache(root: root))
    let signed = URL(string: "https://user:secret@subscription.example/tv.json?token=topsecret")!
    let client = CatalogClient(site: source("s"), origin: signed, jarURL: nil)
    let key = WatchNowRows.key(category: Category(id: "1", name: "Movies"), client: client, profile: "main")
    // A signed origin never enters a disk key or index.
    #expect(!key.contains("topsecret") && !key.contains("user:secret") && !key.contains("subscription.example"))
    let first = WatchNowRows(answers: answers, profile: "main")
    first.load(key, force: false, context: "") { [Video(id: "old", name: "Old")] }
    await settle {
        answers.kept([Video].self, for: key)?.value.first?.id == "old"
            && answers.kept([String].self, for: AnswerCache.watchNowRowsIndex("main"))?.value == [key]
    }

    let second = WatchNowRows(answers: answers, profile: "main")
    await second.restore()
    #expect(second.rows[key]?.videos.first?.id == "old")
    // Fresh: the source is not asked. A forced refresh replaces the row and its disk copy.
    second.load(key, force: false, context: "") { Issue.record("a fresh row asked its source"); return [] }
    second.load(key, force: true, context: "") { [Video(id: "forced", name: "Forced")] }
    await settle { answers.kept([Video].self, for: key)?.value.first?.id == "forced" }
    #expect(second.rows[key]?.videos.first?.id == "forced")
    #expect(answers.kept([Video].self, for: key)?.value.first?.id == "forced")
    // Closed while the disk is read: nothing comes back into the retired rows.
    let retired = WatchNowRows(answers: answers, profile: "main")
    retired.load(key, force: true, context: "") { [Video(id: "late", name: "Late")] }
    retired.close()
    await retired.restore()
    try await Task.sleep(for: .milliseconds(100))
    #expect(retired.rows[key]?.videos.first?.id != "late")

    // Another profile has its own rows.
    let other = WatchNowRows(answers: answers, profile: "kid")
    await other.restore()
    #expect(other.rows.isEmpty)
}

/// #8845: the Recommendations row's home is read from disk before the source answers, with its picks and categories
/// shown at once and no error while the kept copy is fresh.
@Test @MainActor func recommendationHomeComesBackFromDiskBeforeTheSourceAnswers() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let answers = AnswerCache(media: MediaCache(root: root))
    let client = CatalogClient(site: source("s"), origin: origin, jarURL: nil)
    let date = Date()
    let key = AnswerCache.watchNowRecommendationsKey(origin.absoluteString, subscriptionDate: date, site: client.site.key)
    let picked = try #require(Recommendation(json: ["vod_name": .string("Title")], origin: origin, isIndex: false))
    let home = RecommendationHome(items: [picked], categories: [Category(id: "1", name: "Movies")])
    #expect(answers.store(home, for: key, fetched: date))
    #expect(!key.contains("subscription.example"))

    let model = RecommendationModel(answers: answers)
    // The same key twice, as a subscription listing a source twice gives.
    await model.restore([key, key])
    await model.load(client: client, subscriptionDate: date, force: false)
    #expect(model.items.map(\.name) == ["Title"])
    #expect(model.categories.map(\.id) == ["1"])
    #expect(!model.busy)
    #expect(model.error == nil)

    // An hour old: still shown at once, while the source is asked again.
    #expect(answers.store(home, for: key, fetched: date.addingTimeInterval(-3600)))
    let later = RecommendationModel(answers: answers)
    let load = Task { await later.load(client: client, subscriptionDate: date) }
    await settle { !later.items.isEmpty }
    #expect(later.items.map(\.name) == ["Title"])
    load.cancel()
    await load.value
    #expect(!later.busy)
}

/// The comics and novels rows (#7014) wait to be switched on, and a backup carries that.
@MainActor @Test func favoriteComicsAndNovelsRowsAreOffUntilSwitchedOn() throws {
    let suite = "WatchNowOff-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = WatchNowLayout(defaults: defaults)
    #expect(!layout.shows("mangaFavorites") && !layout.shows("novelFavorites") && layout.shows("favorites"))
    layout.setShows("mangaFavorites", true)
    layout.setShows("favorites", false)
    #expect(layout.shows("mangaFavorites") && !layout.shows("novelFavorites") && !layout.shows("favorites"))
    let again = WatchNowLayout(defaults: defaults)
    #expect(again.shows("mangaFavorites") && !again.shows("favorites"))
    layout.setShows("mangaFavorites", false)
    layout.setShows("favorites", true)
    #expect(!layout.shows("mangaFavorites") && layout.shows("favorites") && layout.hiddenSections.isEmpty)
}

/// The recently read rows (#10787) wait to be switched on too, and list started books by when they were read.
@MainActor @Test func recentlyReadRowsAreOffUntilSwitchedOnAndNewestFirst() throws {
    let suite = "WatchNowRecent-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = WatchNowLayout(defaults: defaults)
    #expect(!layout.shows("mangaRecent") && !layout.shows("novelRecent"))
    layout.setShows("mangaRecent", true)
    #expect(layout.shows("mangaRecent") && !layout.shows("novelRecent") && !layout.shows("mangaFavorites"))

    func book(_ name: String, chapters read: Int = 3, at seconds: Double) -> NovelLibrary.ShelfBook {
        NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "s", url: "https://s.test/" + name, name: name), chapterIndex: read,
                               updated: Date(timeIntervalSince1970: seconds))
    }
    let shelf = [book("older", at: 100), book("unread", chapters: 0, at: 300), book("newer", at: 200)]
    #expect(NovelLibrary.recentlyRead(shelf).map(\.book.name) == ["newer", "older"])
}
