import Foundation
import Testing
@testable import TVCore

@MainActor private final class MemoryCloud: CloudValueStore {
    var values: [String: Data] = [:]
    var dictionaryRepresentation: [String: Any] { values }
    var synchronizations = 0
    var available = true
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    func synchronize() -> Bool { synchronizations += 1; return available }
}

/// One device holding names by id, with its own ledger folder and defaults.
@MainActor private final class Device {
    var names: [String: String]
    var others: [String: String]
    let defaults: UserDefaults
    let directory: URL
    let sync: CloudSync
    init(_ cloud: MemoryCloud, names: [String: String] = [:], directory: URL? = nil, defaults: UserDefaults? = nil) {
        self.names = names
        others = [:]
        self.defaults = defaults ?? UserDefaults(suiteName: "cloudsync." + UUID().uuidString)!
        self.directory = directory ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        sync = CloudSync(cloud: cloud, directory: self.directory, defaults: self.defaults)
        sync.register("names", current: { [unowned self] in self.names },
                      apply: { [unowned self] in self.names = Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0.value) }) })
        sync.register("others", current: { [unowned self] in self.others },
                      apply: { [unowned self] in self.others = Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0.value) }) })
    }
}

@Test @MainActor func additionsAndRemovalsReachTheOtherDevice() {
    let cloud = MemoryCloud()
    let phone = Device(cloud), tv = Device(cloud)
    phone.names["a"] = "Alpha"
    phone.sync.flush()
    tv.sync.flush()
    #expect(tv.names == ["a": "Alpha"])
    tv.names["a"] = nil
    tv.sync.flush()
    phone.sync.flush()
    #expect(phone.names.isEmpty)
    // The removal is remembered, so the phone's next pass doesn't bring it back.
    tv.sync.flush()
    #expect(tv.names.isEmpty)
}

@Test @MainActor func twoDevicesAddingAtOnceKeepBoth() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"]), mac = Device(cloud, names: ["b": "Beta"])
    phone.sync.flush()
    mac.sync.flush()
    phone.sync.flush()
    #expect(phone.names == ["a": "Alpha", "b": "Beta"])
    #expect(mac.names == phone.names)
}

@Test @MainActor func theNewerEditOfOneItemWins() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"]), mac = Device(cloud)
    let start = Date(timeIntervalSince1970: 1_000_000)
    phone.sync.flush(now: start)
    mac.sync.flush(now: start.addingTimeInterval(1))
    mac.names["a"] = "Renamed"
    mac.sync.flush(now: start.addingTimeInterval(10))
    // The phone's edit is earlier, so the Mac's stays on both.
    phone.names["a"] = "Older"
    phone.sync.flush(now: start.addingTimeInterval(5))
    #expect(phone.names == ["a": "Renamed"])
    mac.sync.flush(now: start.addingTimeInterval(11))
    #expect(mac.names == ["a": "Renamed"])
}

/// A player's history and sync ledger are separate: going offline can delay a saved position's upload.
@MainActor private final class HistoryDevice {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let history: PlaybackHistory
    let sync: CloudSync
    private let suite = "history-sync." + UUID().uuidString

    init(_ cloud: MemoryCloud) {
        history = PlaybackHistory(file: directory.appending(path: "history.json"))
        sync = CloudSync(cloud: cloud, directory: directory.appending(path: "sync"), defaults: UserDefaults(suiteName: suite)!)
        let history = history
        sync.register("history", modifiedAt: { $0.updatedAt }, current: { Dictionary(uniqueKeysWithValues: history.entries.map { ($0.id, $0) }) },
                      apply: { history.adopt($0.map(\.value)) })
    }

    func record(_ episode: String, position: Double = 60, at date: Date) {
        let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Source",
                                             videoID: "series", videoName: "Series", episodeID: episode, episodeName: "Episode " + episode, episodeFlag: "line")
        history.record(context, position: position, duration: 1800, now: date)
    }

    func clean() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

@Test @MainActor func aDelayedHistoryUploadDoesNotReplaceMoreRecentViewing() {
    let cloud = MemoryCloud(), start = Date(timeIntervalSince1970: 4_000_000)
    let mac = HistoryDevice(cloud), phone = HistoryDevice(cloud)
    defer { mac.clean(); phone.clean() }
    mac.record("17", at: start)
    // The Mac's upload is delayed until after the phone has watched and uploaded episode 18.
    phone.record("18", at: start.addingTimeInterval(60))
    phone.sync.flush(now: start.addingTimeInterval(90))
    mac.sync.flush(now: start.addingTimeInterval(120))
    phone.sync.flush(now: start.addingTimeInterval(150))
    #expect(mac.history.entries.first?.context.episodeID == "18")
    #expect(phone.history.entries.first?.context.episodeID == "18")
    #expect(PlaybackHistory(file: phone.directory.appending(path: "history.json")).entries.first?.context.episodeID == "18")
}

@Test @MainActor func delayedHistoryDoesNotResurrectARemovedShow() {
    let cloud = MemoryCloud(), start = Date(timeIntervalSince1970: 4_000_000)
    let mac = HistoryDevice(cloud), phone = HistoryDevice(cloud)
    defer { mac.clean(); phone.clean() }
    mac.record("17", at: start)
    phone.record("18", at: start.addingTimeInterval(60))
    phone.sync.flush(now: start.addingTimeInterval(90))
    phone.history.clear()
    phone.sync.flush(now: start.addingTimeInterval(120))
    mac.sync.flush(now: start.addingTimeInterval(150))
    phone.sync.flush(now: start.addingTimeInterval(180))
    #expect(mac.history.entries.isEmpty)
    #expect(phone.history.entries.isEmpty)
    // Deliberate playback after the deletion is still allowed to add the show again.
    mac.record("17", at: start.addingTimeInterval(200))
    mac.sync.flush(now: start.addingTimeInterval(230))
    phone.sync.flush(now: start.addingTimeInterval(260))
    #expect(phone.history.entries.first?.context.episodeID == "17")
}

@Test func aLocalEditIsStampedAfterWhatItReplacesEvenWithAClockBehind() {
    let ahead = Date(timeIntervalSince1970: 2_000_000)
    var ledger = CloudSyncLedger<String>()
    ledger.merge({ var other = CloudSyncLedger<String>(); other.note(["a": "Remote"], now: ahead); return other }())
    ledger.note(["a": "Local"], now: ahead.addingTimeInterval(-60))
    #expect(ledger.records["a"]!.stamp > ahead)
    ledger.note([:], now: ahead.addingTimeInterval(-60))
    #expect(ledger.records["a"]!.value == nil)
}

/// Removing items while iCloud sync is off must not delete the cloud copy when sync is turned back on (#2446).
@Test @MainActor func turningOffAndBackOnRestoresCloudItemsInsteadOfDeletingThem() {
    let cloud = MemoryCloud(), start = Date().addingTimeInterval(-60)
    let mac = Device(cloud, names: ["a": "Alpha", "b": "Beta"]), phone = Device(cloud)
    mac.sync.flush(now: start)
    phone.sync.flush(now: start.addingTimeInterval(1))
    mac.sync.setEnabled(false)
    // Local removal and addition while sync is off; another device edits a synced item meanwhile.
    mac.names["a"] = nil
    mac.names["c"] = "Charlie"
    phone.names["b"] = "Beta 2"
    phone.sync.flush(now: start.addingTimeInterval(10))
    mac.sync.setEnabled(true)
    phone.sync.flush(now: start.addingTimeInterval(20))
    #expect(mac.names == ["a": "Alpha", "b": "Beta 2", "c": "Charlie"])
    #expect(phone.names == mac.names)
}

/// Turning sync off, clearing local data, restarting the app, and turning sync back on still restores iCloud (#2446).
@Test @MainActor func turningOffClearingRestartingAndTurningBackOnRestoresCloudBackup() {
    let cloud = MemoryCloud()
    let first = Device(cloud, names: ["a": "Alpha", "b": "Beta"])
    first.sync.flush()
    first.sync.setEnabled(false)
    // App restarts with sync still off and an empty local store, then the viewer turns sync back on.
    let reopened = Device(cloud, names: [:], directory: first.directory, defaults: first.defaults)
    reopened.sync.start()
    #expect(reopened.names.isEmpty)
    reopened.sync.setEnabled(true)
    #expect(reopened.names == ["a": "Alpha", "b": "Beta"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.values == ["a": "Alpha", "b": "Beta"])
}

/// If iCloud has not delivered its copy yet when sync turns back on with an empty local store, nothing is pushed
/// and the later initial sync restores the cloud backup instead of deleting it (#2446).
@Test @MainActor func turningBackOnBeforeInitialSyncDoesNotDeleteCloudBackup() {
    let cloud = MemoryCloud()
    let mac = Device(cloud, names: ["a": "Alpha"])
    mac.sync.flush()
    let backup = cloud.values
    mac.sync.setEnabled(false)
    mac.names = [:]
    cloud.values = [:]
    mac.sync.setEnabled(true)
    #expect(cloud.values.isEmpty)
    cloud.values = backup
    mac.sync.receive(reason: NSUbiquitousKeyValueStoreInitialSyncChange, keys: nil)
    #expect(mac.names == ["a": "Alpha"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.values == ["a": "Alpha"])
}

/// An unreadable cloud copy is left alone on a normal flush instead of being treated as empty and overwritten.
@Test @MainActor func unreadableCloudCopyIsNotOverwrittenOnFlush() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.sync.flush()
    let unreadable = Data("future format".utf8)
    cloud.values["sync.names"] = unreadable
    phone.names["a"] = "Changed"
    phone.sync.flush()
    #expect(cloud.values["sync.names"] == unreadable)
}

@Test @MainActor func anotherICloudAccountGetsThisDevicesItemsInsteadOfRemovals() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.sync.flush()
    phone.names = [:]
    cloud.values = [:]
    phone.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.records.isEmpty ?? true)
}

/// The second account's copy is left as it is while this build cannot read it: the old account's items stay on
/// the device instead of being pushed over it, and are replaced once its own copy can be read (#2347).
@Test @MainActor func anotherICloudAccountWithAnUnreadableCopyIsNotOverwritten() {
    let cloud = MemoryCloud()
    let tv = Device(cloud, names: ["a": "Alpha"])
    tv.sync.flush(now: Date(timeIntervalSince1970: 1_000_000))
    let unreadable = Data("not a ledger".utf8)
    cloud.values["sync.names"] = unreadable
    tv.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(cloud.values["sync.names"] == unreadable)
    #expect(tv.names == ["a": "Alpha"])
    // Another device of the second account writes a copy this build can read.
    cloud.values = [:]
    let phone = Device(cloud, names: ["b": "Beta"])
    phone.sync.flush(now: Date(timeIntervalSince1970: 1_000_100))
    tv.sync.flush(now: Date(timeIntervalSince1970: 1_000_200))
    #expect(tv.names == ["b": "Beta"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.records["a"] == nil)
}

@Test func ledgersRoundTripCompressed() throws {
    var ledger = CloudSyncLedger<[String]>()
    ledger.note(["a": Array(repeating: "same text", count: 200)], now: Date())
    let data = try #require(CloudSync.encode(ledger))
    #expect(data.count < 400)
    #expect(CloudSync.decode(CloudSyncLedger<[String]>.self, from: data) == ledger)
}

/// A kind may take what the others leave of iCloud's 1 MB, less headroom; once iCloud says it is full, nothing more
/// until Sync Now.
@Test @MainActor func roomIsWhatTheOtherKindsLeave() {
    let cloud = MemoryCloud()
    let phone = Device(cloud)
    cloud.values["sync.names"] = Data(count: 100_000)
    cloud.values["sync.files"] = Data(count: 300_000)
    let others = 100_000 + "sync.names".utf8.count
    #expect(phone.sync.room(for: "files") == CloudSync.storeLimit - CloudSync.headroom - others)
    #expect(phone.sync.usedBytes == others + 300_000 + "sync.files".utf8.count)
    phone.sync.receive(reason: NSUbiquitousKeyValueStoreQuotaViolationChange, keys: nil)
    #expect(phone.sync.status.full && phone.sync.room(for: "files") == nil)
}

/// A flush that finds the cloud's bytes unchanged takes nothing from them, but a local change made since still
/// goes up on that same flush, and the other device still receives it.
@Test @MainActor func anUnchangedCloudCopyStillLetsLocalChangesUp() {
    let cloud = MemoryCloud()
    let phone = Device(cloud), tv = Device(cloud)
    phone.names["a"] = "Alpha"
    phone.sync.flush()
    // Nothing changed anywhere: the cloud value is not rewritten.
    let settled = cloud.values["sync.names"]
    phone.sync.flush()
    #expect(cloud.values["sync.names"] == settled)
    // Changed here, with the cloud copy untouched since the last flush: still noted and pushed.
    phone.names["b"] = "Beta"
    phone.sync.flush()
    #expect(cloud.values["sync.names"] != settled)
    tv.sync.flush()
    #expect(tv.names == ["a": "Alpha", "b": "Beta"])
    // A removal likewise, and it does not come back on the next unchanged flush.
    phone.names["a"] = nil
    phone.sync.flush()
    phone.sync.flush()
    tv.sync.flush()
    #expect(tv.names == ["b": "Beta"])
}

/// A list that couldn't be read is damage, not something removed here: iCloud gives it back, and other devices keep theirs.
@Test @MainActor func aDamagedListComesBackFromTheCloudInsteadOfBeingRemovedThere() {
    let cloud = MemoryCloud()
    let phone = Device(cloud), tv = Device(cloud)
    phone.names = ["a": "Alpha", "b": "Beta"]
    phone.sync.flush(); tv.sync.flush()
    phone.names = [:]
    DamagedFile.damaged("names")
    phone.sync.flush(); tv.sync.flush()
    #expect(phone.names == ["a": "Alpha", "b": "Beta"] && tv.names == phone.names)
    // Only that once: what is removed afterwards is removed everywhere.
    phone.names["a"] = nil
    phone.sync.flush(); tv.sync.flush()
    #expect(tv.names == ["b": "Beta"])
}

/// A ledger file that can't be read is not an empty ledger: noting what this device still holds
/// would stamp it newer than another device's removal and bring the deleted item back everywhere,
/// and the first save would destroy the damaged bytes. The cloud's copy rebuilds the ledger, an
/// item only this device has is kept as an addition, and a copy of the damaged bytes stays beside it.
@Test @MainActor func aDamagedLedgerIsRebuiltFromTheCloudAndDoesNotResurrectRemovals() throws {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha", "b": "Beta"]), tv = Device(cloud)
    phone.sync.flush(); tv.sync.flush()
    tv.names["a"] = nil
    tv.sync.flush()
    // The phone's ledger is damaged before it ever sees the removal; it still holds both names,
    // and one the cloud has never heard of.
    let ledgerFile = phone.directory.appending(path: "names.json")
    try Data("not a ledger".utf8).write(to: ledgerFile)
    let recovered = Device(cloud, names: ["a": "Alpha", "b": "Beta", "c": "Gamma"],
                           directory: phone.directory, defaults: phone.defaults)
    recovered.sync.flush(); tv.sync.flush()
    #expect(recovered.names == ["b": "Beta", "c": "Gamma"])
    #expect(tv.names == ["b": "Beta", "c": "Gamma"])
    let kept = try FileManager.default.contentsOfDirectory(atPath: phone.directory.path)
    #expect(kept.contains { $0.hasPrefix("names.json.corrupt-") })
    // The rebuilt ledger is saved and syncs on as usual: a removal now travels.
    recovered.names["b"] = nil
    recovered.sync.flush(); tv.sync.flush()
    #expect(tv.names == ["c": "Gamma"])
}

/// While the cloud's copy can't be read either, a damaged ledger pauses its kind: nothing is
/// pushed over the cloud copy and the damaged file is left exactly as it was.
@Test @MainActor func aDamagedLedgerWithAnUnreadableCloudCopyWaits() throws {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.sync.flush()
    let unreadable = Data("not a ledger".utf8)
    cloud.values["sync.names"] = unreadable
    let ledgerFile = phone.directory.appending(path: "names.json")
    try Data("damaged".utf8).write(to: ledgerFile)
    let recovered = Device(cloud, names: ["a": "Alpha"], directory: phone.directory, defaults: phone.defaults)
    recovered.sync.flush()
    #expect(cloud.values["sync.names"] == unreadable)
    #expect(try Data(contentsOf: ledgerFile) == Data("damaged".utf8))
    #expect(recovered.names == ["a": "Alpha"])
}
