import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://subscription.example/tv.json")!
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

@Test @MainActor func discoverSourceRowsStayApartFromWatchNow() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let layout = WatchNowLayout(defaults: defaults)
    let a = source("a"), b = source("b")
    layout.toggleDiscover(a, origin: origin)
    layout.toggleDiscover(b, origin: origin)
    #expect(layout.showsOnDiscover(a, origin: origin))
    #expect(!layout.contains(a, origin: origin))
    layout.reorderDiscover(layout.discoverRows.reversed())
    #expect(WatchNowLayout(defaults: defaults).discoverRows == [b, a].map { WatchNowLayout.row($0, origin: origin) })
    let moved = URL(string: "https://moved.example/tv.json")!
    layout.moveOrigin(from: origin, to: moved)
    #expect(layout.showsOnDiscover(b, origin: moved))
    layout.toggleDiscover(b, origin: moved)
    #expect(layout.discoverRows == [WatchNowLayout.row(a, origin: moved)])
}

@Test @MainActor func discoverCategoryRowsStayApartFromWatchNow() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let layout = WatchNowLayout(defaults: defaults)
    let row = WatchNowLayout.customRow(source("a"), origin: origin, kind: .category, value: "movie", title: "Movies")
    layout.toggleDiscoverCustom(row)
    #expect(layout.containsDiscoverCustom(row))
    #expect(!layout.containsCustom(row))
    #expect(WatchNowLayout(defaults: defaults).discoverRows == [row])
    let moved = URL(string: "https://moved.example/tv.json")!
    layout.moveOrigin(from: origin, to: moved)
    #expect(layout.discoverRows == [WatchNowLayout.customRow(source("a"), origin: moved, kind: .category, value: "movie", title: "Movies")])
    layout.toggleDiscoverCustom(layout.discoverRows[0])
    #expect(layout.discoverRows.isEmpty)
}
