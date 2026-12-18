import Foundation
import Testing
@testable import TVCore

/// Continue Watching, skip times and TMDB choices moved from JSON files and UserDefaults keys into `UserDatabase`.
private final class Folder {
    let url = FileManager.default.temporaryDirectory.appending(path: "userdata-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var json: URL { url.appending(path: "playback-history-v1.json") }
    var database: URL { UserDatabase.url(folder: url) }
}

private final class Suite {
    let name = "userdata." + UUID().uuidString
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    deinit { EpisodeSkipSettings.keep(in: nil, for: defaults); defaults.removePersistentDomain(forName: name) }
}

private func context(_ video: String, episode: String = "1", origin: String = "https://example.com/sub.json") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: origin)!, sourceKey: "source", sourceName: "Movies", videoID: video, videoName: "Video " + video,
                           episodeID: episode, episodeName: "Episode " + episode, episodeFlag: "line")
}

private func entry(_ video: String, at seconds: Double, position: Double = 60) -> PlaybackHistoryEntry {
    PlaybackHistoryEntry(context: context(video), position: position, duration: 1200, updatedAt: Date(timeIntervalSince1970: seconds))
}

/// The rows on disk, newest first, read past any history's in-memory snapshot.
private func rows(_ url: URL) throws -> [(entry: PlaybackHistoryEntry, seq: Int)] {
    let database = try #require(UserDatabase.open(url))
    return try database.read { db in
        try db.query("SELECT entry, seq FROM history ORDER BY updated DESC, seq DESC") {
            (try JSONDecoder().decode(PlaybackHistoryEntry.self, from: $0.data(0) ?? Data()), $0.int(1))
        }
    }
}

@Test @MainActor func historyIsCopiedFromItsJSONFileOnceAndTheFileIsLeftAsItWas() async throws {
    let folder = Folder()
    let old = (0..<5).map { entry("v\($0)", at: Double(100 + $0)) } + [entry("v1", at: 50)]
    let data = try JSONEncoder().encode(old)
    try data.write(to: folder.json)
    let history = PlaybackHistory(file: folder.json, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache")))
    // As the JSON file opened: newest first, each title once.
    #expect(history.entries.map(\.context.videoID) == ["v4", "v3", "v2", "v1", "v0"])
    #expect(try rows(folder.database).map(\.entry) == history.entries)
    // An older build's file stays as it was, for a release.
    #expect(try Data(contentsOf: folder.json) == data)

    // Not copied again, even when the file changes afterwards (an older build ran in between).
    history.record(context("new"), position: 30, duration: 600, now: Date(timeIntervalSince1970: 500))
    #expect(await history.flushPersistence())
    try JSONEncoder().encode([entry("stale", at: 900)]).write(to: folder.json)
    let database = try #require(UserDatabase.open(folder.database))
    let copied = try database.write { db in
        var copied = false
        try UserDatabase.importOnce("history", db) { copied = true }
        return copied
    }
    #expect(!copied)
    #expect(try rows(folder.database).map(\.entry.context.videoID) == ["new", "v4", "v3", "v2", "v1", "v0"])
}

/// An old entry whose name alone makes the JSON file `bytes` long, as a long title or header can.
private func longEntry(bytes: Int) -> PlaybackHistoryEntry {
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source",
                                         sourceName: "Movies", videoID: "long",
                                         videoName: String(repeating: "x", count: bytes),
                                         episodeID: "1", episodeName: "Episode 1", episodeFlag: "line")
    return PlaybackHistoryEntry(context: context, position: 60, duration: 1200, updatedAt: Date(timeIntervalSince1970: 100))
}

@Test @MainActor func anOldHistoryFileOverTheOldLimitIsStillCopiedIn() throws {
    // #7734: over the old 2 MiB the copy was silently skipped and noted as done, so the history vanished.
    let folder = Folder()
    let data = try JSONEncoder().encode([longEntry(bytes: 3 * 1024 * 1024)])
    #expect(data.count > 2 * 1024 * 1024)
    try data.write(to: folder.json)
    let history = PlaybackHistory(file: folder.json, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache")))
    #expect(history.entries.map(\.context.videoID) == ["long"])
    #expect(history.importError == nil)
    #expect(try rows(folder.database).map(\.entry) == history.entries)
    #expect(try Data(contentsOf: folder.json) == data)
}

@Test @MainActor func anOldHistoryFileTooLargeToCopyInIsLeftAsItWasAndSaidSo() async throws {
    let folder = Folder()
    let data = try JSONEncoder().encode([longEntry(bytes: PlaybackHistoryPersistence.largestImport + 1)])
    try data.write(to: folder.json)
    let history = PlaybackHistory(file: folder.json, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache")))
    #expect(history.entries.isEmpty)
    #expect(history.importError != nil)
    // Not noted as copied: the next launch tries again, and the file is untouched meanwhile.
    let database = try #require(UserDatabase.open(folder.database))
    #expect(try database.read { try $0.scalar("SELECT 1 FROM imported WHERE store = 'history'") } == nil)
    #expect(try Data(contentsOf: folder.json) == data)
    // New history still saves, into the database, never over the old file.
    history.record(context("new"), position: 30, duration: 600, now: Date(timeIntervalSince1970: 500))
    #expect(await history.flushPersistence())
    #expect(try rows(folder.database).map(\.entry.context.videoID) == ["new"])
    #expect(try Data(contentsOf: folder.json) == data)
}

@Test @MainActor func aPlayingVideoRewritesOnlyItsOwnRowAndTheListKeepsItsLimitAndOrder() async throws {
    let folder = Folder()
    let history = PlaybackHistory(file: folder.json, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache")))
    for index in 0..<(PlaybackHistory.limit + 5) {
        history.record(context("v\(index)"), position: 60, duration: 1200, now: Date(timeIntervalSince1970: Double(1000 + index)))
    }
    #expect(await history.flushPersistence())
    var saved = try rows(folder.database)
    #expect(saved.count == PlaybackHistory.limit)
    #expect(saved.map(\.entry) == history.entries)
    #expect(saved.last?.entry.context.videoID == "v5")
    let before = Dictionary(saved.map { ($0.entry.id, $0.seq) }, uniquingKeysWith: { first, _ in first })

    // Progress every few seconds: one row changes, the other 199 are not written again.
    let playing = context("v100")
    for step in 1...10 {
        history.record(playing, position: 60 + Double(step) * 5, duration: 1200, now: Date(timeIntervalSince1970: Double(5000 + step)))
        #expect(await history.flushPersistence())
    }
    saved = try rows(folder.database)
    #expect(saved.map(\.entry) == history.entries)
    #expect(saved.first?.entry.context.videoID == "v100" && saved.first?.entry.position == 110)
    let after = Dictionary(saved.map { ($0.entry.id, $0.seq) }, uniquingKeysWith: { first, _ in first })
    #expect(after.filter { $0.key != playing.id && before[$0.key] != $0.value }.isEmpty)

    // Removing, marking and moving reach the file too.
    history.remove(context("v6").id)
    history.moveOrigin(from: URL(string: "https://example.com/sub.json")!, to: URL(string: "https://example.com/moved.json")!)
    #expect(await history.flushPersistence())
    saved = try rows(folder.database)
    #expect(saved.map(\.entry) == history.entries)
    #expect(saved.allSatisfy { $0.entry.context.origin.absoluteString == "https://example.com/moved.json" })
    history.clear()
    #expect(await history.flushPersistence())
    #expect(try rows(folder.database).isEmpty)
}

@Test @MainActor func historyReadsBackTheSameAfterRelaunch() async throws {
    let folder = Folder()
    var expected: [PlaybackHistoryEntry] = []
    do {
        let history = PlaybackHistory(file: folder.json, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache")))
        history.record(context("a"), position: 10, duration: 100, now: Date(timeIntervalSince1970: 10))
        history.record(context("b"), position: 20, duration: 100, now: Date(timeIntervalSince1970: 20))
        history.markWatched(context("c"), title: true, now: Date(timeIntervalSince1970: 30))
        // Two at the same second keep the order they were played in.
        history.record(context("d"), position: 40, duration: 100, now: Date(timeIntervalSince1970: 30))
        #expect(await history.flushPersistence())
        expected = history.entries
    }
    // A new launch: no writer or connection is left from the first.
    let reopened = PlaybackHistory(file: folder.json, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache")))
    #expect(reopened.entries == expected)
    #expect(reopened.entries.first { $0.context.videoID == "c" }?.isWatched == true)
    // Nothing went to the JSON file.
    #expect(!FileManager.default.fileExists(atPath: folder.json.path))
}

@Test @MainActor func profilesKeepTheirOwnHistoryAndSkipTimes() async throws {
    let main = Folder(), other = Folder()
    let mainSuite = Suite(), otherSuite = Suite()
    EpisodeSkipSettings.keep(in: main.database, for: mainSuite.defaults)
    EpisodeSkipSettings.keep(in: other.database, for: otherSuite.defaults)
    let mainHistory = PlaybackHistory(file: main.json, database: main.database, cache: MediaCache(root: main.url.appending(path: "cache")), defaults: mainSuite.defaults)
    let otherHistory = PlaybackHistory(file: other.json, database: other.database, cache: MediaCache(root: other.url.appending(path: "cache")), defaults: otherSuite.defaults)
    mainHistory.record(context("mine"), position: 10, duration: 100)
    otherHistory.record(context("theirs"), position: 10, duration: 100)
    let scope = context("mine").id
    EpisodeSkipSettings(enabled: true, introEnd: 90).save(scope: scope, defaults: mainSuite.defaults)
    #expect(await mainHistory.flushPersistence())
    #expect(await otherHistory.flushPersistence())
    #expect(try rows(main.database).map(\.entry.context.videoID) == ["mine"])
    #expect(try rows(other.database).map(\.entry.context.videoID) == ["theirs"])
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: mainSuite.defaults).introEnd == 90)
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: otherSuite.defaults).introEnd == 0)
    #expect(EpisodeSkipSettings.syncValues(defaults: otherSuite.defaults).isEmpty)
    // Kept in the database, not as a defaults key.
    #expect(mainSuite.defaults.data(forKey: EpisodeSkipSettings.titlePrefix + scope) == nil)
    // Removing a title from Continue Watching forgets its times, as before.
    mainHistory.remove(scope)
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: mainSuite.defaults).introEnd == 0)
}

@Test @MainActor func skipTimesMoveInOnceAndSyncAsTheyDidFromDefaults() throws {
    let folder = Folder(), suite = Suite(), legacy = Suite()
    let scopes = (0..<4).map { EpisodeSkipSettings.scope(origin: URL(string: "https://example.com/sub.json")!, source: "s", video: "v\($0)") }
    for (index, scope) in scopes.enumerated() {
        for defaults in [suite.defaults, legacy.defaults] {
            EpisodeSkipSettings(enabled: true, introEnd: Double(60 + index), outroLength: 90, introStart: 5, outroTail: 10).save(scope: scope, defaults: defaults)
        }
    }
    // A key that isn't a title's scope stays out of sync, as before.
    suite.defaults.set(try JSONEncoder().encode(EpisodeSkipSettings(introEnd: 1)), forKey: EpisodeSkipSettings.titlePrefix + "odd")
    legacy.defaults.set(try JSONEncoder().encode(EpisodeSkipSettings(introEnd: 1)), forKey: EpisodeSkipSettings.titlePrefix + "odd")
    let before = EpisodeSkipSettings.syncValues(defaults: suite.defaults)
    EpisodeSkipSettings.keep(in: folder.database, for: suite.defaults)
    #expect(EpisodeSkipSettings.syncValues(defaults: suite.defaults) == before)
    #expect(before.count == 4)
    for scope in scopes { #expect(EpisodeSkipSettings.load(scope: scope, defaults: suite.defaults) == EpisodeSkipSettings.load(scope: scope, defaults: legacy.defaults)) }
    // The keys stay for an older build.
    #expect(suite.defaults.data(forKey: EpisodeSkipSettings.titlePrefix + scopes[0]) != nil)

    // Another device's merge: one changed, one removed, one new; the same on both kinds of storage.
    var items = before.filter { $0.key != scopes[1] }.map { CloudSyncItem(id: $0.key, value: $0.value, stamp: Date()) }
    items.removeAll { $0.id == scopes[2] }
    var changed = EpisodeSkipSettings(introEnd: 200, outroLength: 30); changed.enabled = false
    items.append(CloudSyncItem(id: scopes[2], value: EpisodeSkipSettings.Times(changed), stamp: Date()))
    let added = EpisodeSkipSettings.scope(origin: URL(string: "https://example.com/sub.json")!, source: "s", video: "new")
    items.append(CloudSyncItem(id: added, value: EpisodeSkipSettings.Times(changed), stamp: Date()))
    EpisodeSkipSettings.adopt(items, defaults: suite.defaults)
    EpisodeSkipSettings.adopt(items, defaults: legacy.defaults)
    #expect(EpisodeSkipSettings.syncValues(defaults: suite.defaults) == EpisodeSkipSettings.syncValues(defaults: legacy.defaults))
    #expect(EpisodeSkipSettings.syncValues(defaults: suite.defaults)[scopes[1]] == nil)

    // A subscription's new address carries them along.
    let new = URL(string: "https://example.com/new.json")!
    EpisodeSkipSettings.moveOrigin(from: URL(string: "https://example.com/sub.json")!, to: new, defaults: suite.defaults)
    EpisodeSkipSettings.moveOrigin(from: URL(string: "https://example.com/sub.json")!, to: new, defaults: legacy.defaults)
    #expect(EpisodeSkipSettings.syncValues(defaults: suite.defaults) == EpisodeSkipSettings.syncValues(defaults: legacy.defaults))
    #expect(EpisodeSkipSettings.syncValues(defaults: suite.defaults).keys.allSatisfy { $0.contains("new.json") })

    // The next launch reads the file, and the keys a later older build might have left are not copied again.
    let saved = EpisodeSkipSettings.syncValues(defaults: suite.defaults)
    suite.defaults.set(try JSONEncoder().encode(EpisodeSkipSettings(introEnd: 7)), forKey: EpisodeSkipSettings.titlePrefix + scopes[3])
    try #require(UserDatabase.open(folder.database)).read { _ in }
    EpisodeSkipSettings.keep(in: nil, for: suite.defaults)
    EpisodeSkipSettings.keep(in: folder.database, for: suite.defaults)
    #expect(EpisodeSkipSettings.syncValues(defaults: suite.defaults) == saved)
}

@Test @MainActor func skipTimesSyncBetweenADatabaseDeviceAndAKeysDevice() throws {
    let cloud = SourceSyncCloud()
    let folder = Folder(), phone = Suite(), mac = Suite()
    let phoneLedger = Folder(), macLedger = Folder()
    EpisodeSkipSettings.keep(in: folder.database, for: phone.defaults)
    func device(_ suite: Suite, _ ledger: Folder) -> CloudSync {
        let sync = CloudSync(cloud: cloud, directory: ledger.url, defaults: suite.defaults)
        let defaults = suite.defaults
        sync.register("episodeSkipTimes", current: { EpisodeSkipSettings.syncValues(defaults: defaults) },
                      apply: { EpisodeSkipSettings.adopt($0, defaults: defaults) })
        return sync
    }
    let phoneSync = device(phone, phoneLedger), macSync = device(mac, macLedger)
    let scope = EpisodeSkipSettings.scope(origin: URL(string: "https://example.com/sub.json")!, source: "s", video: "v")
    EpisodeSkipSettings(enabled: true, introEnd: 90, outroLength: 120).save(scope: scope, defaults: phone.defaults)
    phoneSync.changed("episodeSkipTimes")
    phoneSync.flush(); macSync.flush()
    #expect(EpisodeSkipSettings.syncValues(defaults: mac.defaults) == EpisodeSkipSettings.syncValues(defaults: phone.defaults))
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: mac.defaults).introEnd == 90)
    // And back: a removal on the keys device reaches the database one.
    EpisodeSkipSettings.remove(scope: scope, defaults: mac.defaults)
    macSync.changed("episodeSkipTimes")
    macSync.flush(); phoneSync.flush()
    #expect(EpisodeSkipSettings.syncValues(defaults: phone.defaults).isEmpty)
}

@Test @MainActor func historySyncAndBackupsSeeTheSameEntriesFromTheDatabaseAsFromTheFile() async throws {
    let folder = Folder(), suite = Suite()
    let old = (0..<6).map { entry("v\($0)", at: Double(100 + $0), position: Double(10 * $0 + 5)) }
    try JSONEncoder().encode(old).write(to: folder.json)
    let fileHistory = PlaybackHistory(file: folder.json, cache: MediaCache(root: folder.url.appending(path: "cache-a")), defaults: suite.defaults)
    let fileCopy = folder.url.appending(path: "copy.json")
    try FileManager.default.copyItem(at: folder.json, to: fileCopy)
    let databaseHistory = PlaybackHistory(file: fileCopy, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache-b")), defaults: suite.defaults)
    // iCloud's `current` for "history" reads `entries`.
    #expect(databaseHistory.entries == fileHistory.entries)

    // A backup made from either is the same; restored into either, both hold the same.
    let profile = Profile.main
    let fromFile = BackupLibrary(defaults: suite.defaults, playback: suite.defaults, history: fileHistory).snapshot(profile, subscriptions: [])
    let fromDatabase = BackupLibrary(defaults: suite.defaults, playback: suite.defaults, history: databaseHistory).snapshot(profile, subscriptions: [])
    #expect(fromDatabase.history == fromFile.history)
    let sorted = JSONEncoder(); sorted.outputFormatting = .sortedKeys
    #expect(try sorted.encode(fromFile.history) == sorted.encode(fromDatabase.history))
    var backup = fromFile
    backup.history = [entry("restored", at: 900), entry("v2", at: 950, position: 999)]
    for mode in [BackupMode.merge, .replace] {
        _ = BackupLibrary(defaults: suite.defaults, playback: suite.defaults, history: fileHistory).restore(backup, subscriptions: [], mode: mode)
        _ = BackupLibrary(defaults: suite.defaults, playback: suite.defaults, history: databaseHistory).restore(backup, subscriptions: [], mode: mode)
        #expect(databaseHistory.entries == fileHistory.entries)
        #expect(await databaseHistory.flushPersistence())
        #expect(try rows(folder.database).map(\.entry) == databaseHistory.entries)
    }
    // Another device's merged history (`adopt`) lands the same way.
    let synced = [entry("cloud", at: 2000)] + old
    fileHistory.adopt(synced); databaseHistory.adopt(synced)
    #expect(databaseHistory.entries == fileHistory.entries)
    #expect(await databaseHistory.flushPersistence())
    #expect(try rows(folder.database).map(\.entry) == databaseHistory.entries)
}

@Test @MainActor func aDatabaseThatCannotOpenLeavesEverythingInItsOldPlace() async throws {
    let folder = Folder(), suite = Suite()
    // Not a database: what a damaged file looks like.
    try Data(repeating: 7, count: 8192).write(to: folder.database)
    #expect(UserDatabase.open(folder.database) == nil)
    try JSONEncoder().encode([entry("old", at: 100)]).write(to: folder.json)
    let history = PlaybackHistory(file: folder.json, database: folder.database, cache: MediaCache(root: folder.url.appending(path: "cache")))
    #expect(history.entries.map(\.context.videoID) == ["old"])
    history.record(context("new"), position: 10, duration: 100)
    #expect(await history.flushPersistence())
    let saved = try JSONDecoder().decode([PlaybackHistoryEntry].self, from: Data(contentsOf: folder.json))
    #expect(saved.map(\.context.videoID) == ["new", "old"])
    // The damaged file is never deleted: it is the viewer's data.
    #expect(try Data(contentsOf: folder.database) == Data(repeating: 7, count: 8192))

    EpisodeSkipSettings.keep(in: folder.database, for: suite.defaults)
    EpisodeSkipSettings(enabled: true, introEnd: 30).save(scope: "x", defaults: suite.defaults)
    #expect(suite.defaults.data(forKey: EpisodeSkipSettings.titlePrefix + "x") != nil)
    #expect(EpisodeSkipSettings.load(scope: "x", defaults: suite.defaults).introEnd == 30)

    let choices = folder.url.appending(path: "tmdb-choices.json")
    let url = folder.database
    let store = TMDBMatchStore(database: nil, choicesURL: choices, choicesDatabase: { UserDatabase.open(url) })
    await store.choose(TMDBMatchStore.Choice.none, for: "s|v")
    #expect(await store.choice(for: "s|v") == TMDBMatchStore.Choice.none)
    #expect(FileManager.default.fileExists(atPath: choices.path))
}

@Test func tmdbChoicesMoveInOnceAndRoundTrip() async throws {
    let folder = Folder()
    let choices = folder.url.appending(path: "tmdb-choices.json")
    let old: [String: TMDBMatchStore.Choice] = ["s|a": .none, "s|b": .work(.tv, 42, season: 2)]
    let data = try JSONEncoder().encode(old)
    try data.write(to: choices)
    let url = folder.database
    let store = TMDBMatchStore(database: nil, choicesURL: choices, choicesDatabase: { UserDatabase.open(url) })
    #expect(await store.choice(for: "s|b") == .work(.tv, 42, season: 2))
    await store.choose(.work(.movie, 7, season: nil), for: "s|c")
    await store.choose(nil, for: "s|a")
    // The old file is left as it was.
    #expect(try Data(contentsOf: choices) == data)
    try #require(UserDatabase.open(url)).read { _ in }
    // The next launch reads the rows, not the file again.
    try JSONEncoder().encode(["s|z": TMDBMatchStore.Choice.none]).write(to: choices)
    let reopened = TMDBMatchStore(database: nil, choicesURL: choices, choicesDatabase: { UserDatabase.open(url) })
    #expect(await reopened.choice(for: "s|a") == nil)
    #expect(await reopened.choice(for: "s|b") == .work(.tv, 42, season: 2))
    #expect(await reopened.choice(for: "s|c") == .work(.movie, 7, season: nil))
    #expect(await reopened.choice(for: "s|z") == nil)
}

/// What one save costs while a video plays, with a full history (200 titles): the JSON file (build 82) against the
/// database. Off unless `USERDATA_BENCH` is set (`TEST_RUNNER_USERDATA_BENCH=1` for a simulator run); prints its numbers.
@Test(.enabled(if: ProcessInfo.processInfo.environment["USERDATA_BENCH"] != nil)) @MainActor
func playbackHistorySaveCost() async throws {
    func cpu() -> Double {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
    func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
    func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
    let saves = 120
    for useDatabase in [false, true] {
        let folder = Folder()
        let history = PlaybackHistory(file: folder.json, database: useDatabase ? folder.database : nil, cache: MediaCache(root: folder.url.appending(path: "cache")))
        for index in 0..<PlaybackHistory.limit {
            let video = PlaybackHistoryContext(origin: URL(string: "https://example.com/subscription/\(index % 7).json")!, sourceKey: "source-\(index % 13)",
                sourceName: "Source \(index % 13)", videoID: "video-\(index)-\(UUID().uuidString)", videoName: "A Rather Long Series Title Number \(index)",
                poster: URL(string: "https://img.example.com/posters/\(index)/large.jpg"), episodeID: "https://cdn.example.com/play/\(index)/12.m3u8",
                episodeName: "第12集", episodeFlag: "线路一")
            history.record(video, position: 600, duration: 2700, now: Date(timeIntervalSince1970: Double(1_000_000 + index)))
        }
        #expect(await history.flushPersistence())
        let playing = try #require(history.entries.last?.context)
        let wal = URL(fileURLWithPath: folder.database.path + "-wal")
        let memory = footprint()
        let walBefore = size(wal), dbBefore = size(folder.database)
        var jsonBytes = 0
        let start = cpu(), clock = Date()
        for step in 1...saves {
            history.record(playing, position: 600 + Double(step) * 5, duration: 2700, now: Date(timeIntervalSince1970: Double(2_000_000 + step)))
            #expect(await history.flushPersistence())
            if !useDatabase { jsonBytes += size(folder.json) }
        }
        let spent = cpu() - start, wall = Date().timeIntervalSince(clock)
        let written = useDatabase ? size(wal) - walBefore + max(0, size(folder.database) - dbBefore) : jsonBytes
        print("USERDATA_BENCH \(useDatabase ? "database" : "json"): \(written / saves) bytes/save, \(String(format: "%.3f", spent / Double(saves) * 1000)) ms CPU/save, \(String(format: "%.3f", wall / Double(saves) * 1000)) ms wall/save, json file \(size(folder.json)) B, db \(size(folder.database)) B, footprint \(memory / 1024) KB -> \(footprint() / 1024) KB")
    }
}
