import Foundation
import Testing
@testable import TVCore

@Test func differentValuesStampedAlikeSettleOnOne() {
    let stamp = Date(timeIntervalSince1970: 1_800_000_000)
    var phone = CloudSyncLedger<String>(), mac = CloudSyncLedger<String>()
    phone.records["a"] = CloudSyncRecord(value: "一", stamp: stamp)
    mac.records["a"] = CloudSyncRecord(value: "二", stamp: stamp)
    let before = phone
    phone.merge(mac)
    mac.merge(before)
    #expect(phone == mac)
    // Settled: neither has anything new for the other, so neither sends again.
    let phoneTook = phone.merge(mac), macTook = mac.merge(phone)
    #expect(!phoneTook && !macTook)
}

@Test func aPlaceThatMovedKeepsItsDateAndOtherEditsTakeTheirs() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var ledger = CloudSyncLedger<NovelLibrary.ShelfBook>()
    var entry = syncBook(1, chapter: 3, updated: start)
    ledger.note([entry.id: entry], now: start.addingTimeInterval(500), movedAt: \.updated)
    #expect(ledger.records[entry.id]?.stamp == start)
    entry.mark(NovelBookmark(chapterIndex: 3, chapterTitle: "第3章", position: 0.2, excerpt: "…"))
    ledger.note([entry.id: entry], now: start.addingTimeInterval(600), movedAt: \.updated)
    #expect(ledger.records[entry.id]?.stamp == start.addingTimeInterval(600))
    entry.chapterIndex = 4
    entry.updated = start.addingTimeInterval(650)
    ledger.note([entry.id: entry], now: start.addingTimeInterval(900), movedAt: \.updated)
    #expect(ledger.records[entry.id]?.stamp == start.addingTimeInterval(650))
}

/// #8254: a bookmark added to a copy at an older place, noticed later, keeps the newer place the ledger holds.
@Test func aBookmarkAtAnOlderPlaceKeepsTheNewerPlaceInTheLedger() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var ledger = CloudSyncLedger<NovelLibrary.ShelfBook>()
    let readOn = syncBook(1, chapter: 12, updated: start.addingTimeInterval(100))
    ledger.note([readOn.id: readOn], now: start.addingTimeInterval(110), movedAt: \.updated, combining: NovelLibrary.combining)
    var edited = syncBook(1, chapter: 5, updated: start)
    edited.mark(NovelBookmark(chapterIndex: 5, chapterTitle: "第5章 红月", position: 0.2, excerpt: "…", created: start.addingTimeInterval(200)))
    ledger.note([edited.id: edited], now: start.addingTimeInterval(300), movedAt: \.updated, combining: NovelLibrary.combining)
    #expect(ledger.records[edited.id]?.value?.chapterIndex == 12)
    #expect(ledger.records[edited.id]?.value?.updated == start.addingTimeInterval(100))
    #expect(ledger.records[edited.id]?.value?.bookmarks.count == 1)
    #expect(ledger.records[edited.id]?.stamp == start.addingTimeInterval(300))
}

/// Fills a device the way a heavy user's library looks, from real-world sizes: LX scripts of 5–90 KB, a Venera
/// repository's worth of comic sources, a 3,000-source book list toggled wholesale, a full Continue Reading.
@MainActor private func fill(_ device: SourceSyncDevice) {
    for index in 0..<10 { device.addLX("音源\(index)", origin: "https://raw.githubusercontent.com/example/lx-sources/main/source-\(index).js") }
    for (index, size) in [5_000, 12_000, 30_000, 90_000].enumerated() {
        device.addLX("本地音源\(index)", script: obfuscatedScript(bytes: size, seed: UInt64(index + 1)))
    }
    for index in 0..<3 { device.addExtension("扩展\(index)", origin: "https://example.com/music/extension-\(index).js") }
    device.addExtension("本地扩展", script: obfuscatedScript(bytes: 15_000, seed: 9))
    device.manga.addRepository(MangaSources.veneraRepository)
    device.manga.addRepository(URL(string: "https://git.example.com/comics/index.json")!)
    for index in 0..<35 { device.installComic("sync_size_\(index)", origin: "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/source_\(index).js") }
    device.installComic("sync_size_pasted", code: obfuscatedScript(bytes: 20_000, seed: 7))
    for index in 0..<6 {
        let address = URL(string: "https://shuyuan.example\(index).com/yuedu/书源\(index).json")!
        device.novels.lock.withLock { device.novels.listed.append(NovelSourceList(address: address, count: 3000, updated: Date(), name: "精品书源\(index)")) }
    }
    device.novels.setEnabled(false, for: (0..<3000).map { "https://m.xbiquge\($0).la#📚笔趣阁\($0)" })
    device.plugins.addSource(URL(string: "https://plugins.carsonn.works/s/angel.json")!, name: "AngelLive")
    for index in 0..<25 { device.installPlugin("plugin.live.\(index)", sha: String(repeating: "ab", count: 32)) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    device.favorites = (0..<200).map { MangaLibrary.Favorite(comic: syncComic($0), added: start.addingTimeInterval(Double($0))) }
    device.history = (0..<MangaLibrary.historyLimit).map { syncProgress($0, chapter: $0 % 120, at: start.addingTimeInterval(Double($0))) }
    device.shelf = (0..<150).map { index in
        var entry = syncBook(index, updated: start.addingTimeInterval(Double(index)))
        for mark in 0..<4 {
            entry.mark(NovelBookmark(chapterIndex: mark * 30, chapterTitle: "第\(mark * 30)章 迷雾", position: 0.3,
                                     excerpt: "克莱恩睁开眼睛，窗外是廷根市的红月，女神的庇佑在蒸汽中沉浮。他记下这一句。"))
        }
        return entry
    }
}

/// Every kind, exported as the cloud holds it and applied on a fresh device, comes out the same.
@Test @MainActor func everyKindRoundTripsToAFreshDevice() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud)
    defer { phone.clean() }
    fill(phone)
    phone.sync.flush()
    let exported = SourceSyncCloud()
    exported.values = cloud.values
    let fresh = SourceSyncDevice(exported)
    defer { fresh.clean() }
    fresh.sync.flush()
    #expect(fresh.lx.syncValues == phone.lx.syncValues)
    #expect(fresh.extensions.syncValues == phone.extensions.syncValues)
    #expect(fresh.manga.syncValues == phone.manga.syncValues)
    #expect(fresh.manga.syncRepositories == phone.manga.syncRepositories)
    #expect(fresh.novels.syncLists == phone.novels.syncLists)
    #expect(fresh.novels.syncSwitches == phone.novels.syncSwitches)
    #expect(fresh.plugins.syncSources == phone.plugins.syncSources)
    #expect(fresh.plugins.syncInstalled == phone.plugins.syncInstalled)
    #expect(MangaLibrary.syncValues(fresh.favorites) == MangaLibrary.syncValues(phone.favorites))
    #expect(MangaLibrary.syncValues(fresh.history) == MangaLibrary.syncValues(phone.history))
    #expect(NovelLibrary.syncValues(fresh.shelf) == NovelLibrary.syncValues(phone.shelf))
    // Settled: the fresh device has nothing to send back.
    let settled = exported.values
    fresh.sync.flush()
    #expect(exported.values == settled)
}

/// iCloud key-value storage holds 1 MB for the app, and `CloudSync` refuses a kind over 256 KB. Measures every new kind
/// for a heavy user's library.
@Test @MainActor func aHeavyLibraryFitsICloudKeyValueStorage() {
    let cloud = SourceSyncCloud(), device = SourceSyncDevice(cloud)
    defer { device.clean() }
    fill(device)
    device.sync.flush()
    var total = 0
    for (key, data) in cloud.values.sorted(by: { $0.key < $1.key }) {
        print("iCloud size \(key): \(data.count) bytes")
        #expect(data.count <= CloudSync.valueLimit, "\(key)")
        total += data.count
    }
    print("iCloud size, every source kind: \(total) bytes")
    #expect(cloud.values.count == 11)
    #expect(total <= 384 * 1024)
}
