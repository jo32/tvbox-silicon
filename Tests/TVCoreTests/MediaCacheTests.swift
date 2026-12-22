import Foundation
import Testing
@testable import TVCore

@Test func diskCachePersistsExpiresAndRejectsDownloadsFromBeforeDeletion() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root, budget: 100)
    let now = Date()
    let old = cache.ticket()
    #expect(cache.store(Data([1,2,3]), for: "episode1", kind: .danmaku, scope: "series", ttl: 60, ticket: old, now: now))
    // The index lands on disk off the lock (#3620); a second instance reads what it says.
    cache.waitForPendingWrites()
    #expect(MediaCache(root: root, budget: 100).data(for: "episode1", kind: .danmaku, scope: "series", now: now) == Data([1,2,3]))
    cache.remove(scope: "series")
    #expect(cache.data(for: "episode1", kind: .danmaku, scope: "series") == nil)
    #expect(!cache.store(Data([4]), for: "late", kind: .danmaku, scope: "series", ttl: 60, ticket: old))
    cache.store(Data([5]), for: "short", kind: .artwork, ttl: 1, ticket: cache.ticket(), now: now)
    #expect(cache.data(for: "short", kind: .artwork, now: now.addingTimeInterval(2)) == nil)
    let beforeClear = cache.ticket()
    cache.clear()
    #expect(!cache.store(Data([6]), for: "late", kind: .artwork, ttl: 60, ticket: beforeClear))
    #expect(cache.summary().bytes == 0)
}

@Test func cachePrefixBoundsReadsAndLeavesFullReadsIntact() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date()
    let payload = Data([1, 2, 3, 4])
    let cache = MediaCache(root: root.appending(path: "valid"), budget: 100)
    #expect(cache.store(payload, for: "answer", kind: .catalog, ttl: 60, ticket: cache.ticket(), now: now))
    cache.waitForPendingWrites()
    #expect(cache.prefix(for: "answer", kind: .catalog, count: 2, now: now) == Data([1, 2]))
    #expect(cache.prefix(for: "answer", kind: .catalog, count: payload.count + 1, now: now) == payload)
    #expect(cache.prefix(for: "answer", kind: .catalog, count: 0, now: now) == Data())
    #expect(cache.prefix(for: "answer", kind: .catalog, count: -1, now: now) == nil)
    #expect(cache.data(for: "answer", kind: .catalog, now: now) == payload)

    let expiredRoot = root.appending(path: "expired")
    let expired = MediaCache(root: expiredRoot, budget: 100)
    #expect(expired.store(Data([5]), for: "expired", kind: .catalog, ttl: 1, ticket: expired.ticket(), now: now))
    expired.waitForPendingWrites()
    let afterExpiry = now.addingTimeInterval(2)
    #expect(expired.prefix(for: "expired", kind: .catalog, count: 1, now: afterExpiry) == nil)
    expired.waitForPendingWrites()
    // The Settings storage rows must drop expired bytes without a separate summary or store.
    #expect(expired.bytesByKind()[.catalog] == nil)
    #expect(expired.store(Data([6]), for: "expired", kind: .catalog, ttl: 1, ticket: expired.ticket(), now: afterExpiry))
    #expect(expired.data(for: "expired", kind: .catalog, now: afterExpiry) == Data([6]))
    #expect(expired.data(for: "expired", kind: .catalog, now: afterExpiry.addingTimeInterval(1)) == nil)
    expired.waitForPendingWrites()
    #expect(expired.bytesByKind()[.catalog] == nil)
    #expect(expired.summary(now: afterExpiry.addingTimeInterval(2)).bytes == 0)

    let missingRoot = root.appending(path: "missing")
    let missing = MediaCache(root: missingRoot, budget: 100)
    #expect(missing.store(Data([6, 7]), for: "missing", kind: .catalog, ttl: 60, ticket: missing.ticket(), now: now))
    missing.waitForPendingWrites()
    let missingFile = try #require(try FileManager.default.contentsOfDirectory(at: missingRoot, includingPropertiesForKeys: nil)
        .first(where: { MediaCache.isEntryName($0.lastPathComponent) }))
    try FileManager.default.removeItem(at: missingFile)
    #expect(missing.prefix(for: "missing", kind: .catalog, count: 1, now: now) == nil)
    missing.waitForPendingWrites()
    #expect(missing.bytesByKind()[.catalog] == nil)

    let changedRoot = root.appending(path: "changed")
    let changed = MediaCache(root: changedRoot, budget: 100)
    #expect(changed.store(Data([8, 9, 10]), for: "changed", kind: .catalog, ttl: 60, ticket: changed.ticket(), now: now))
    changed.waitForPendingWrites()
    let changedFile = try #require(try FileManager.default.contentsOfDirectory(at: changedRoot, includingPropertiesForKeys: nil)
        .first(where: { MediaCache.isEntryName($0.lastPathComponent) }))
    try Data([8, 9]).write(to: changedFile, options: .atomic)
    #expect(changed.prefix(for: "changed", kind: .catalog, count: 1, now: now) == nil)
    changed.waitForPendingWrites()
    #expect(changed.bytesByKind()[.catalog] == nil)
    #expect(changed.summary(now: now).bytes == 0)
}

@Test func cacheRetainsOnlyTwentyWorkMappingsAndProtectsHistoryUnderPressure() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root, budget: 100)
    let now = Date()
    for index in 0..<22 {
        cache.store(Data([UInt8(index)]), for: String(index), kind: .lookup, ttl: 100, ticket: cache.ticket(), now: now.addingTimeInterval(Double(index)))
    }
    #expect(cache.summary(now: now).lookups == 20)
    #expect(cache.data(for: "0", kind: .lookup, now: now) == nil)
    #expect(cache.data(for: "21", kind: .lookup, now: now) != nil)
    cache.clear(); cache.prioritize(["history"])
    cache.store(Data(repeating: 1, count: 60), for: "saved", kind: .danmaku, scope: "history", ttl: 100, ticket: cache.ticket(), now: now)
    cache.store(Data(repeating: 2, count: 60), for: "browsing", kind: .artwork, ttl: 100, ticket: cache.ticket(), now: now.addingTimeInterval(1))
    #expect(cache.data(for: "saved", kind: .danmaku, scope: "history", now: now) != nil)
    #expect(cache.data(for: "browsing", kind: .artwork, now: now) == nil)
    // The index's save, still under way off the lock, is not counted (it was now and then: 62 or 227).
    #expect(cache.summary(now: now).bytes == 60)
}

@Test @MainActor func deletingHistoryCleansSeriesContentAndTimesButKeepsAddressMappings() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let suite = "history-cache." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
    let cache = MediaCache(root: root.appending(path: "cache"))
    let history = PlaybackHistory(file: root.appending(path: "history.json"), cache: cache, defaults: defaults)
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub")!, sourceKey: "a", sourceName: "Source", videoID: "v", videoName: "Series",
        poster: URL(string: "https://example.com/poster.jpg"), episodeID: "e", episodeName: "第1集", episodeFlag: "line")
    history.record(context, position: 10, duration: 2000)
    EpisodeSkipSettings(enabled: true, introEnd: 90).save(scope: context.id, defaults: defaults)
    let ticket = cache.ticket()
    for kind in [MediaCache.Kind.danmaku, .catalog] { cache.store(Data([1]), for: "content", kind: kind, scope: context.id, ttl: 100, ticket: ticket) }
    cache.store(Data([2]), for: "cover", kind: .artwork, scope: PosterResource.artworkScope(context.poster!), ttl: 100, ticket: ticket)
    cache.store(Data([3]), for: "address", kind: .lookup, ttl: 100, ticket: ticket)
    history.remove([context.id])
    #expect(history.entries.isEmpty)
    #expect(cache.summary().danmaku == 0)
    #expect(cache.summary().catalogs == 0)
    #expect(cache.summary().artwork == 0)
    #expect(cache.summary().lookups == 1)
    #expect(EpisodeSkipSettings.load(scope: context.id, defaults: defaults).introEnd == 0)
    #expect(!cache.store(Data([4]), for: "late", kind: .danmaku, scope: context.id, ttl: 100, ticket: ticket))
    history.record(context, position: 12, duration: 2000)
    EpisodeSkipSettings(enabled: true, introEnd: 45).save(scope: context.id, defaults: defaults)
    cache.clear()
    #expect(history.entries.count == 1)
    #expect(EpisodeSkipSettings.load(scope: context.id, defaults: defaults).introEnd == 45)
}

@Test @MainActor func sourcePinsPersistAreSubscriptionQualifiedAndKeepOtherOrdering() throws {
    let suite = "pins." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","name":"A","type":1,"api":"https://example.com/a"},{"key":"b","name":"B","type":1,"api":"https://example.com/b"},{"key":"c","name":"C","type":1,"api":"https://example.com/c"}]}"#.utf8), origin: URL(string: "https://example.com/sub")!)
    let pins = PinnedSources(defaults: defaults)
    pins.toggle(config.sites[2], origin: config.origin); pins.toggle(config.sites[0], origin: config.origin)
    #expect(pins.arrange(config.sites, origin: config.origin).map(\.key) == ["c","a","b"])
    #expect(PinnedSources(defaults: defaults).contains(config.sites[2], origin: config.origin))
    #expect(!pins.contains(config.sites[2], origin: URL(string: "https://other.example/sub")!))
    pins.toggle(config.sites[2], origin: config.origin)
    #expect(pins.arrange(config.sites, origin: config.origin).map(\.key) == ["a","b","c"])
}

@Test func summaryMeasuresTheStoreOnDiskSweepingOrphansAndLostFiles() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root, budget: 100)
    let now = Date()
    #expect(cache.store(Data([1, 2, 3]), for: "small", kind: .artwork, ttl: 100, ticket: cache.ticket(), now: now))
    #expect(cache.store(Data(repeating: 4, count: 40), for: "big", kind: .danmaku, ttl: 100, ticket: cache.ticket(), now: now))
    // A crash between writing a file and saving its index entry (#3744) leaves a file the index never
    // saw: the storage card charged it to cache while `summary` did not count it and `prune` kept it.
    let orphan = String(repeating: "e", count: 64)
    try Data([9, 9, 9, 9]).write(to: root.appending(path: orphan))
    cache.waitForPendingWrites()
    #expect(cache.summary(now: now).bytes == 43) // measured on disk; the orphan is swept, not counted
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: orphan).path))
    // iOS can purge Library/Caches on its own, losing files the index still counts.
    cache.waitForPendingWrites()
    for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where MediaCache.isEntryName(name) {
        try FileManager.default.removeItem(at: root.appending(path: name))
    }
    #expect(cache.summary(now: now).bytes == 0)
}

/// The storage card's Cache slice is what Clear Local Cache removes and nothing else (#6426): the rest of Caches holds
/// what it never clears (on Apple TV subscriptions, plugin sign-ins and music scripts), and tmp holds work in progress.
@Test func theCacheSliceIsWhatClearLocalCacheRemoves() {
    let home = "/var/mobile/Containers/Data/Application/ABC"
    let bundle = "com.jo32.yingxia.ios"
    for path in ["/Library/Caches/YingxiaMedia-v1/ab/cd.bin", "/Library/Caches/com.tvbox.yingxia/MangaImages/0f3a",
                 "/Library/Caches/\(bundle)/Cache.db", "/Library/Caches/\(bundle)/Cache.db-wal",
                 "/Library/Caches/\(bundle)/fsCachedData/1A2B",
                 "/tmp/rescue-123-550E8400-E29B-41D4-A716-446655440000.bin",
                 "/tmp/rescue-550E8400-E29B-41D4-A716-446655440000.bin",
                 "/Library/Caches/BufferAhead/123-550E8400-E29B-41D4-A716-446655440000.chunks",
                 "/Library/Caches/BufferAhead/123-550E8400-E29B-41D4-A716-446655440000.hls/seg1.ts",
                 "/Library/Caches/NovelReadAloud/0123456789abcdef0123/kokoro-zf_xiaobei/0123456789abcdef0123456789abcdef.pcm",
                 "/Library/Caches/SubtitleDownloads/ab/cd.srt", "/Library/Caches/SubtitleDownloads/index.json"] {
        #expect(LocalCacheFiles.clears(home + path, bundleID: bundle), "\(path)")
    }
    for path in ["/Library/Caches/\(bundle)/WebKit/NetworkCache/x", "/Library/Caches/com.tvbox.yingxia/LXSources/a.js",
                 "/Library/Caches/com.tvbox.yingxia/EmbeddedPlugins/k/profile/files/mybd_cookie", "/Library/Caches/Downloads/x.mp4",
                 "/Library/Caches/Snapshots/s.ktx", "/tmp/relay-123-abc.mp4", "/Library/Application Support/YingxiaMedia-v1/x",
                 "/tmp/rescue-notes.bin", "/tmp/rescue-0-550E8400-E29B-41D4-A716-446655440000.bin",
                 "/Library/Caches/rescue-123-550E8400-E29B-41D4-A716-446655440000.bin",
                 "/Library/Caches/BufferAheadNotes/x", "/tmp/BufferAhead/x",
                 "/Library/Caches/NovelReadAloudNotes/x.pcm", "/Library/Caches/SubtitleDownloads2/x.srt",
                 "/Library/Caches/GeneratedSubtitlesOld/x.json", "/tmp/NovelReadAloud/x.pcm",
                 // Generated subtitle tracks are kept: they take a long time to make again.
                 "/Library/Caches/GeneratedSubtitles/0123456789abcdef0123456789abcdef.json"] {
        #expect(!LocalCacheFiles.clears(home + path, bundleID: bundle), "\(path)")
    }
    #expect(!LocalCacheFiles.clears(home + "/Library/Caches/\(bundle)/Cache.db", bundleID: nil))
}
