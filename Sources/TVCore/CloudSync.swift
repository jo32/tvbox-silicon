import Foundation

/// iCloud key-value storage, or a stand-in in tests. Without the iCloud entitlement (a sideloaded
/// build) the system store keeps values on this device only, so nothing breaks; it just doesn't sync.
@MainActor public protocol CloudValueStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    @discardableResult func synchronize() -> Bool
    /// Every key and value in the store, to tell how much of iCloud's room it takes.
    var dictionaryRepresentation: [String: Any] { get }
}

extension NSUbiquitousKeyValueStore: CloudValueStore {}

/// One synced item: its value, or nil once it was removed, and when that last changed on any device.
public struct CloudSyncRecord<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var value: Value?
    public var stamp: Date
    public init(value: Value?, stamp: Date) { self.value = value; self.stamp = stamp }
}

/// A live item after a merge, with when it last changed, for stores that order by it.
public struct CloudSyncItem<Value: Sendable>: Sendable {
    public let id: String
    public let value: Value
    public let stamp: Date
}

/// Every item a device knows, removed ones included, so a removal travels to other devices like an
/// addition does. Each item's newest change wins.
public struct CloudSyncLedger<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var records: [String: CloudSyncRecord<Value>] = [:]
    public init() {}

    /// Stamps changes when they are noticed, unless the value already records when it changed (playback history).
    /// That date must survive delayed uploads; otherwise an idle/offline device's old position can win on reconnect.
    /// `movedAt`, for a reading place, is when the place last moved: a value that moved since its last stamp takes that
    /// date, so the place read last wins even when it is noticed late; any other edit (a bookmark) is stamped when noticed.
    /// With `combining`, such an edit takes `combining(place, edited)` so it keeps the newer place this record already
    /// holds instead of rolling it back.
    @discardableResult public mutating func note(_ current: [String: Value], now: Date, modifiedAt: ((Value) -> Date)? = nil,
                                                 movedAt: ((Value) -> Date)? = nil,
                                                 combining: ((Value, Value) -> Value)? = nil) -> Bool {
        var changed = false
        for (id, value) in current where records[id]?.value != value {
            let previous = records[id]
            var stored = value
            let stamp: Date
            if let modifiedAt {
                stamp = modifiedAt(value)
            } else if let movedAt {
                let moved = movedAt(value)
                if let previous, let kept = previous.value, let combining, moved <= previous.stamp, movedAt(kept) > moved {
                    // A bookmark or new chapters here: the place another device reached more recently stays.
                    stored = combining(kept, value)
                    stamp = Self.after(previous.stamp, now)
                } else {
                    stamp = previous.map { moved > $0.stamp ? moved : Self.after($0.stamp, now) } ?? moved
                }
            } else {
                stamp = Self.after(previous?.stamp, now)
            }
            records[id] = CloudSyncRecord(value: stored, stamp: stamp)
            changed = true
        }
        for (id, record) in records where record.value != nil && current[id] == nil {
            records[id] = CloudSyncRecord(value: nil, stamp: Self.after(record.stamp, now))
            changed = true
        }
        return changed
    }

    /// Drops live items absent from `current` without stamping them as removals, so items removed while
    /// iCloud sync was off do not wipe the cloud copy when sync is turned back on.
    @discardableResult mutating func forgetMissing(_ current: [String: Value]) -> Bool {
        var changed = false
        for (id, record) in records where record.value != nil && current[id] == nil {
            records.removeValue(forKey: id)
            changed = true
        }
        return changed
    }

    /// Older app versions stamped history at upload time. Read their values' own dates before comparing them;
    /// deletion dates have no value to recover and keep their original meaning.
    @discardableResult mutating func useModificationDates(_ modifiedAt: ((Value) -> Date)?) -> Bool {
        guard let modifiedAt else { return false }
        var changed = false
        for (id, record) in records {
            guard let value = record.value else { continue }
            let stamp = modifiedAt(value)
            if stamp != record.stamp { records[id]?.stamp = stamp; changed = true }
        }
        return changed
    }

    /// Takes each item's newer change from another device's ledger. True when a value changed here.
    /// With `movedAt` and `combining`, a change that did not move the reading place (a bookmark, new chapters) keeps
    /// the place read more recently from either side, with the other changes of the copy edited later
    /// (`combining(place, edited)`): the later place wins and the edit still travels.
    @discardableResult public mutating func merge(_ other: Self, movedAt: ((Value) -> Date)? = nil,
                                                 combining: ((Value, Value) -> Value)? = nil) -> Bool {
        var changed = false
        for (id, theirs) in other.records {
            if let mine = records[id] {
                if let movedAt, let combining, let myValue = mine.value, let theirValue = theirs.value, myValue != theirValue {
                    let myMoved = movedAt(myValue), theirMoved = movedAt(theirValue)
                    if mine.stamp > theirs.stamp {
                        if theirMoved > myMoved {
                            let combined = combining(theirValue, myValue)
                            if combined != myValue {
                                records[id] = CloudSyncRecord(value: combined, stamp: mine.stamp)
                                changed = true
                            }
                        }
                        continue
                    }
                    if mine.stamp < theirs.stamp {
                        let combined = myMoved > theirMoved ? combining(myValue, theirValue) : theirValue
                        if records[id]?.value != combined || records[id]?.stamp != theirs.stamp { changed = true }
                        records[id] = CloudSyncRecord(value: combined, stamp: theirs.stamp)
                        continue
                    }
                    if myMoved != theirMoved {
                        let combined = myMoved > theirMoved ? combining(myValue, theirValue) : combining(theirValue, myValue)
                        if combined != mine.value {
                            records[id] = CloudSyncRecord(value: combined, stamp: mine.stamp)
                            changed = true
                        }
                        continue
                    }
                }
                if mine.stamp > theirs.stamp { continue }
                // Two devices that stamped different values alike would each keep their own and send it back forever;
                // both pick the same one instead.
                if mine.stamp == theirs.stamp, mine.value == theirs.value || !Self.precedes(mine.value, theirs.value) { continue }
            }
            if records[id]?.value != theirs.value { changed = true }
            records[id] = theirs
        }
        return changed
    }

    /// An order every device agrees on, for values stamped alike: by their JSON.
    private static func precedes(_ a: Value?, _ b: Value?) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let x = try? encoder.encode(a), let y = try? encoder.encode(b) else { return false }
        return x.lexicographicallyPrecedes(y)
    }

    /// Forgets removals older than `date`; every device has long since seen them.
    public mutating func prune(before date: Date) {
        records = records.filter { $0.value.value != nil || $0.value.stamp >= date }
    }

    public var live: [CloudSyncItem<Value>] {
        records.compactMap { id, record in record.value.map { CloudSyncItem(id: id, value: $0, stamp: record.stamp) } }
    }

    public var values: [String: Value] { records.compactMapValues(\.value) }
    var removed: Set<String> { Set(records.lazy.filter { $0.value.value == nil }.map(\.key)) }

    private static func after(_ previous: Date?, _ now: Date) -> Date {
        guard let previous, previous >= now else { return now }
        return previous.addingTimeInterval(0.001)
    }
}

@MainActor private protocol CloudSyncChannel: AnyObject {
    var delay: Duration { get }
    func flush(_ cloud: any CloudValueStore, now: Date)
    /// iCloud's account changed: what this device holds is the other account's, so the next flush takes the
    /// cloud's copy as this account's whole truth instead of merging the two.
    func adoptAccount()
    /// Sync was turned back on: local items missing since it was turned off must not become cloud deletions.
    func rejoin()
}

/// One kind of data (favorites, history, …): what it holds on this device, how to take what other
/// devices changed, and the ledger that tells the two apart. The ledger is kept in a file, since
/// tvOS aborts apps whose defaults grow large.
@MainActor private final class SyncChannel<Value: Codable & Equatable & Sendable>: CloudSyncChannel {
    let key: String
    let file: URL
    let delay: Duration
    /// The most compressed bytes this kind's ledger may take in iCloud.
    let limit: Int
    let modifiedAt: ((Value) -> Date)?
    let movedAt: ((Value) -> Date)?
    let combining: ((Value, Value) -> Value)?
    let migrateID: ((String) -> String?)?
    let current: @MainActor () -> [String: Value]
    let apply: @MainActor ([CloudSyncItem<Value>]) -> Void
    var ledger: CloudSyncLedger<Value>
    /// Set by `adoptAccount()`: the ledger now describes another account's past, so the next flush starts from
    /// the new account's copy.
    var adoptingAccount = false
    /// Set by `rejoin()`: the next flush restores cloud items absent locally instead of stamping them removed.
    var rejoining = false
    /// The cloud's copy was sent back only to rename its items (`migrateID`) since launch.
    private var rewrote = false

    init(key: String, file: URL, delay: Duration, limit: Int, modifiedAt: ((Value) -> Date)?, movedAt: ((Value) -> Date)?,
         combining: ((Value, Value) -> Value)?, migrateID: ((String) -> String?)?, current: @escaping @MainActor () -> [String: Value],
         apply: @escaping @MainActor ([CloudSyncItem<Value>]) -> Void) {
        self.key = key; self.file = file; self.delay = delay; self.limit = limit; self.current = current; self.apply = apply
        self.migrateID = migrateID
        self.modifiedAt = modifiedAt; self.movedAt = movedAt; self.combining = combining
        ledger = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(CloudSyncLedger<Value>.self, from: $0) } ?? CloudSyncLedger()
    }

    /// Rename live keys and tombstones together so migration cannot resurrect a removal. `removed` holds the new names
    /// already taken away: an older build knows only the old name, so its copy of the item never hears of the removal,
    /// and each reorder there stamps it newer (#8686). Those stay removed; `held` names them.
    private func migrate(_ copy: inout CloudSyncLedger<Value>, removed: Set<String>, held: inout Set<String>) -> Bool {
        guard let migrateID else { return false }
        var changed = false
        for (id, record) in copy.records {
            let next = migrateID(id)
            guard next != id else { continue }
            changed = true
            copy.records[id] = nil
            if let next, record.value != nil, removed.contains(next) { held.insert(next); continue }
            if let next, (copy.records[next]?.stamp ?? .distantPast) < record.stamp { copy.records[next] = record }
        }
        return changed
    }

    func flush(_ cloud: any CloudValueStore, now: Date) {
        let cutoff = now.addingTimeInterval(-CloudSync.removalLifetime)
        if adoptingAccount {
            // Nothing goes up until the new account's own copy has been read: one this build cannot read is
            // left alone and tried again, never replaced with what the old account left here (#2347).
            if adopt(cloud, cutoff: cutoff, now: now) { adoptingAccount = false; rejoining = false }
            return
        }
        var remote = CloudSyncLedger<Value>()
        if let data = cloud.data(forKey: key) {
            // A copy this build cannot read is left alone rather than treated as empty and overwritten.
            guard let decoded = CloudSync.decode(CloudSyncLedger<Value>.self, from: data) else { return }
            remote = decoded
        }
        let removed = migrateID == nil ? [] : ledger.removed.union(remote.removed)
        var held = Set<String>(), ignored = Set<String>()
        let migrated = migrate(&ledger, removed: removed, held: &held)
        // An older build sends its names back each time they are renamed: once per launch, or the two never stop.
        let rewrite = migrate(&remote, removed: removed, held: &ignored) && !rewrote
        let local = held.isEmpty ? current() : current().filter { !held.contains($0.key) }
        let forgot = rejoining && ledger.forgetMissing(local)
        rejoining = false
        let restamped = ledger.useModificationDates(modifiedAt)
        let noted = ledger.note(local, now: now, modifiedAt: modifiedAt, movedAt: movedAt, combining: combining)
        remote.useModificationDates(modifiedAt)
        remote.prune(before: cutoff)
        let incoming = ledger.merge(remote, movedAt: movedAt, combining: combining)
        ledger.prune(before: cutoff)
        if migrated || forgot || restamped || noted || incoming { save() }
        if incoming || !held.isEmpty || (combining != nil && noted && ledger.values != local) { apply(ledger.live) }
        guard rewrite || ledger != remote else { return }
        if rewrite { rewrote = true }
        push(cloud)
    }

    func adoptAccount() { adoptingAccount = true }
    func rejoin() { rejoining = true }

    /// Another iCloud account: its items are the ones to show, and this device's items for the old account must
    /// not travel into it. False while its copy cannot be read, so the next flush tries again instead of pushing.
    private func adopt(_ cloud: any CloudValueStore, cutoff: Date, now: Date) -> Bool {
        // A copy this build cannot read is left alone rather than overwritten with the old account's items.
        guard let data = cloud.data(forKey: key) else {
            // A key the new account has never had starts from what the device holds, so switching to an
            // account that has never synced keeps the subscriptions, favorites and history instead of
            // emptying them.
            let hadRecords = !ledger.records.isEmpty
            ledger = CloudSyncLedger()
            let noted = ledger.note(current(), now: now, modifiedAt: modifiedAt, movedAt: movedAt, combining: combining)
            if hadRecords || noted { save() }
            if noted { push(cloud) }
            return true
        }
        guard var remote = CloudSync.decode(CloudSyncLedger<Value>.self, from: data) else { return false }
        remote.useModificationDates(modifiedAt)
        remote.prune(before: cutoff)
        var held = Set<String>()
        let rewrite = migrate(&remote, removed: remote.removed, held: &held)
        ledger = remote
        save()
        if rewrite { push(cloud) }
        apply(ledger.live)
        return true
    }

    private func push(_ cloud: any CloudValueStore) {
        guard let data = CloudSync.encode(ledger) else { return }
        guard data.count <= limit else {
            Diagnostics.shared.record(.warning, "icloud", "\(key) is \(data.count) bytes, over the \(limit) byte limit; not synced")
            return
        }
        cloud.set(data, forKey: key)
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(ledger).write(to: file, options: .atomic)
        } catch {
            Diagnostics.shared.failure("icloud", "save \(key)", error)
        }
    }
}

/// Keeps favorites, Continue Watching, subscriptions and source choices — and the music, comic, book and live sources
/// people add, with the comic and book shelves (SourceSync.swift) — the same on every device signed in to the same
/// iCloud account, Yingxia Beta and Pro included (one key-value store for every app), through iCloud key-value storage
/// (1 MB in all, which works on Apple TV too). Stores report changes with `changed(_:)`; a pause gathers a burst of them
/// into one write.
@MainActor public final class CloudSync {
    nonisolated public static let enabledKey = "iCloudSync.enabled"
    /// iCloud allows 1 MB per app; every kind together has to fit.
    nonisolated public static let valueLimit = 256 * 1024
    /// iCloud key-value storage's whole room for the app, keys included.
    nonisolated public static let storeLimit = 1024 * 1024
    /// Kept free when one kind takes what the others leave (`room(for:)`), so they can grow between its writes.
    nonisolated static let headroom = 128 * 1024
    nonisolated static let removalLifetime: TimeInterval = 90 * 24 * 3600

    private let cloud: any CloudValueStore
    /// What Settings shows about syncing: when, whether it is running now, and what iCloud refused.
    public let status = CloudSyncStatus()
    private let directory: URL
    private let defaults: UserDefaults
    private var channels: [String: any CloudSyncChannel] = [:]
    private var order: [String] = []
    private var pending: [String: Task<Void, Never>] = [:]
    private var observer: (any NSObjectProtocol)?
    /// `start()` ran: the saved subscriptions are loaded and the notifications are heard.
    private var started = false

    public init(cloud: any CloudValueStore = NSUbiquitousKeyValueStore.default, directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.cloud = cloud; self.defaults = defaults
        #if os(tvOS)
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        self.directory = directory ?? base.appending(path: "icloud-sync")
    }

    /// On unless the viewer turned it off in Settings.
    public var isEnabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Set while a profile other than the main one is open (#1456): only the main profile's library syncs, so nothing
    /// goes up or comes down meanwhile. Cleared, whatever changed on either side merges, as when sync is turned back on.
    public var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            if isSuspended { cancelPending() } else if started, isEnabled { cloud.synchronize(); flush() }
        }
    }

    /// `current` is what this device holds now, by id; `apply` replaces it with the merged result.
    /// `delay` batches changes before upload. `modifiedAt`, when supplied, orders values by their actual change
    /// date instead of upload time; it also reads that date from older versions' ledger records. `movedAt` orders a
    /// reading place by when it moved and its other edits by when they were noticed (see `CloudSyncLedger.note`),
    /// and `combining` joins a newer place with another device's later bookmark or chapter updates.
    /// `limit` is the most compressed bytes the kind may take in iCloud.
    public func register<Value: Codable & Equatable & Sendable>(_ key: String, delay: Duration = .seconds(3),
                                                                limit: Int = CloudSync.valueLimit,
                                                                modifiedAt: ((Value) -> Date)? = nil,
                                                                movedAt: ((Value) -> Date)? = nil,
                                                                combining: ((Value, Value) -> Value)? = nil,
                                                                migrateID: ((String) -> String?)? = nil,
                                                                current: @escaping @MainActor () -> [String: Value],
                                                                apply: @escaping @MainActor ([CloudSyncItem<Value>]) -> Void) {
        let cloudKey = "sync." + key
        if channels[cloudKey] == nil { order.append(cloudKey) }
        channels[cloudKey] = SyncChannel(key: cloudKey, file: directory.appending(path: key + ".json"), delay: delay, limit: limit,
                                         modifiedAt: modifiedAt, movedAt: movedAt, combining: combining, migrateID: migrateID,
                                         current: current, apply: apply)
    }

    /// Listens for other devices' changes and merges everything once.
    public func start() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                              object: nil, queue: .main) { [weak self] note in
                let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
                MainActor.assumeIsolated { self?.receive(reason: reason, keys: keys) }
            }
        }
        started = true
        guard isEnabled, !isSuspended else { return }
        status.unavailable = !cloud.synchronize()
        flush()
    }

    /// Sync Now in Settings: sends what is waiting, asks iCloud for what changed on other devices and merges every kind.
    /// iCloud trades in the background and what it brings arrives as a notification that `receive` merges, so the
    /// spinner stays a moment for that answer before iCloud is asked again.
    public func syncNow(answerWait: Duration = .seconds(1)) async {
        guard started, isEnabled, !isSuspended, !status.syncing else { return }
        status.syncing = true
        defer { status.syncing = false }
        status.full = false
        cancelPending()
        status.unavailable = !cloud.synchronize()
        flush()
        try? await Task.sleep(for: answerWait)
        guard isEnabled, !isSuspended else { return }
        status.unavailable = !cloud.synchronize()
        status.lastSync = Date()
    }

    /// The bytes iCloud holds for the app now, keys included.
    public var usedBytes: Int {
        cloud.dictionaryRepresentation.reduce(0) { $0 + Self.size(key: $1.key, value: $1.value) }
    }

    /// What iCloud's room leaves for `key` once every other value is in, less headroom for them to grow; nil once iCloud
    /// said the store is full, so the kind takes only its fixed share until Sync Now.
    public func room(for key: String) -> Int? {
        guard !status.full else { return nil }
        let key = "sync." + key
        let others = cloud.dictionaryRepresentation.reduce(0) { $1.key == key ? $0 : $0 + Self.size(key: $1.key, value: $1.value) }
        return Self.storeLimit - Self.headroom - others
    }

    nonisolated private static func size(key: String, value: Any) -> Int {
        let bytes = switch value {
        case let data as Data: data.count
        case let text as String: text.utf8.count
        default: 16
        }
        return key.utf8.count + bytes
    }

    /// The app is back in front: asks iCloud for what changed while it was away, as Apple advises. What that
    /// brings arrives as a notification that `receive` merges, an account change included — a viewer switch on
    /// an Apple TV, whose sessions run for days (#584) — so nothing is merged here, and coming back costs no
    /// merge of every kind on the main thread. Before `start()` it does nothing: the first merge waits for the
    /// saved subscriptions to load.
    public func refresh() {
        guard started, isEnabled, !isSuspended else { return }
        cloud.synchronize()
    }

    /// Something changed on this device; it goes up after its kind's pause.
    public func changed(_ key: String) {
        let key = "sync." + key
        guard isEnabled, !isSuspended, pending[key] == nil, let delay = channels[key]?.delay else { return }
        pending[key] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.pending[key] = nil
            self.flush([key])
        }
    }

    /// Sends what is waiting now, as the app goes to the background.
    public func flushPending() {
        let keys = Set(pending.keys)
        cancelPending()
        if !keys.isEmpty { flush(keys) }
    }

    private func cancelPending() {
        for task in pending.values { task.cancel() }
        pending = [:]
    }

    /// Merges the given cloud keys (every kind when nil) both ways.
    func flush(_ keys: Set<String>? = nil, now: Date = Date()) {
        guard isEnabled, !isSuspended else { return }
        for key in order where keys?.contains(key) ?? true { channels[key]?.flush(cloud, now: now) }
        status.lastSync = now
    }

    /// Turned back on: additions and edits from either side merge, and items removed locally while sync
    /// was off are restored from iCloud instead of deleting the cloud copy. Turned off: nothing more is sent.
    public func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
        status.sourceRevision += 1
        if enabled {
            for channel in channels.values { channel.rejoin() }
            start()
        } else {
            cancelPending()
        }
    }

    func receive(reason: Int?, keys: [String]?) {
        if keys == nil || keys?.contains(where: { $0.hasPrefix("source.v1.") }) == true ||
            reason == NSUbiquitousKeyValueStoreAccountChange || reason == NSUbiquitousKeyValueStoreInitialSyncChange {
            status.sourceRevision += 1
        }
        switch reason {
        case NSUbiquitousKeyValueStoreAccountChange:
            // Another iCloud account: its copy is the one to show, and nothing here counts as its past.
            for channel in channels.values { channel.adoptAccount() }
            flush()
        case NSUbiquitousKeyValueStoreQuotaViolationChange:
            Diagnostics.shared.record(.warning, "icloud", "iCloud key-value storage is over its quota")
            // Kinds that take what the others leave (imported files) go back to their fixed share to make room.
            status.full = true
            flush()
        default:
            // The initial sync brings a whole account's store, so it is not limited to the keys it named.
            flush(reason == NSUbiquitousKeyValueStoreInitialSyncChange ? nil : keys.map(Set.init))
        }
    }

    /// An ordered list as each item's place, so two devices' additions merge instead of one list replacing the other.
    nonisolated public static func ranks(_ keys: [String]) -> [String: Int] {
        Dictionary(keys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
    }

    /// The list back from places; two items given the same place on different devices put the newer one first.
    nonisolated public static func ordered(_ items: [CloudSyncItem<Int>]) -> [String] {
        items.sorted { ($0.value, $1.stamp, $0.id) < ($1.value, $0.stamp, $1.id) }.map(\.id)
    }

    nonisolated static func encode<Value>(_ ledger: CloudSyncLedger<Value>) -> Data? {
        guard let json = try? JSONEncoder().encode(ledger) else { return nil }
        return try? (json as NSData).compressed(using: .lzfse) as Data
    }

    nonisolated static func decode<Value>(_ type: CloudSyncLedger<Value>.Type, from data: Data) -> CloudSyncLedger<Value>? {
        guard let json = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? JSONDecoder().decode(type, from: json)
    }
}

/// What Settings shows about iCloud sync. Kept apart from `CloudSync` so only its few values are observed.
@MainActor @Observable public final class CloudSyncStatus {
    /// When this device last traded changes with iCloud; nil until it has this launch.
    public internal(set) var lastSync: Date?
    /// Sync Now is running.
    public internal(set) var syncing = false
    /// iCloud refused to sync: no iCloud account on the device, or a build without iCloud.
    public internal(set) var unavailable = false
    /// iCloud said the app's 1 MB is full.
    public internal(set) var full = false
    fileprivate var sourceRevision = 0
    nonisolated init() {}
}

/// Source-owned settings can contain credentials. Only expose typed, bounded fields the app
/// understands. The panel and all spiders in one CatPawOpen bundle share a profile. Other
/// plugins use the original site key so a name collision in a merged subscription is harmless.
public struct SourcePreferenceScope: Hashable, Sendable {
    fileprivate let id: String
    private let profileKey: String?

    public init?(_ client: CatalogClient) {
        guard let origin = SourceSync.fetchable(client.origin) else { return nil }
        let site = client.site
        if site.isCatPawOpen {
            guard let bundle = try? site.scriptURL(origin: origin) else { return nil }
            // The same identity as EmbeddedNodeHost and LocalJarHost.
            let key = PluginChecksum.sha256(Data((bundle.absoluteString + "\n" + origin.absoluteString).utf8))
            profileKey = key
            id = "catpaw." + key
        } else {
            profileKey = nil
            let identity = [origin.absoluteString, String(site.type), site.sourceKey, site.api].joined(separator: "\n")
            id = "site." + PluginChecksum.sha256(Data(identity.utf8))
        }
    }

    /// Only read the two scalar settings. A plugin's database may also contain accounts.
    public func panelSettings() async -> SourcePanelSettings? {
        guard let profileKey else { return nil }
        #if os(macOS)
        let root = URL.cachesDirectory.appending(path: "com.tvbox.yingxia/JarHost")
        #elseif os(tvOS) || os(iOS)
        let root = EmbeddedNodeHost.storageRoot
        #else
        return nil
        #endif
        #if os(macOS) || os(tvOS) || os(iOS)
        let file = root.appending(path: "Profiles/\(profileKey)/wexfnwconfig.json")
        return await Task.detached(priority: .utility) { SourcePanelSettings.read(file) }.value
        #endif
    }
}

/// Niu Er's configuration center saves /settings/panPriority and /settings/showTranscode
/// before replying to the browser. Never edit the file or send its other contents to iCloud.
public struct SourcePanelSettings: Sendable {
    public let order: SourceDriveOrder?
    public let hideFast: Bool?

    static func read(_ file: URL) -> Self? {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 4 << 20,
              let data = try? Data(contentsOf: file), data.count <= 4 << 20 else { return nil }
        return try? JSONDecoder().decode(Panel.self, from: data).settings
    }

    private struct Panel: Decodable {
        let settings: SourcePanelSettings?
        enum Keys: CodingKey { case settings }
        enum Fields: CodingKey { case panPriority, showTranscode }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            let values = try container.nestedContainer(keyedBy: Fields.self, forKey: .settings)
            let names = ["quark": "夸克", "uc": "UC", "baidu": "百度", "pan115": "115", "pan123": "123",
                         "pan189": "天翼", "new139": "移动云盘", "guangya": "光鸭", "thunder": "迅雷", "direct": "Direct"]
            var order: SourceDriveOrder?
            if let raw = try? values.decode(String.self, forKey: .panPriority), raw.utf8.count <= 128 {
                let ids = raw.components(separatedBy: ",")
                let providers = ids.compactMap { names[$0] }
                if providers.count == ids.count { order = SourceDriveOrder(providers.joined(separator: ">")) }
            }
            let show = try? values.decode(Bool.self, forKey: .showTranscode)
            settings = order == nil && show == nil ? nil : SourcePanelSettings(order: order, hideFast: show.map { !$0 })
        }
    }
}

/// Independent iCloud KVS keys let devices edit different fields offline without replacing
/// each other's settings. KVS resolves simultaneous writes to the same field. Read directly
/// from its account-scoped local copy so an empty account never inherits another user's data.
extension CloudSync {
    private enum SourceField: String { case driveOrder, hideFast }

    private func sourceKey(_ field: SourceField, _ scope: SourcePreferenceScope) -> String? {
        _ = status.sourceRevision
        guard isEnabled, !isSuspended else { return nil }
        return "source.v1." + scope.id + "." + field.rawValue
    }

    private func write(_ value: Data?, field: SourceField, scope: SourcePreferenceScope) {
        guard let key = sourceKey(field, scope), cloud.data(forKey: key) != value else { return }
        cloud.set(value, forKey: key)
        status.sourceRevision += 1
    }

    /// Dismissing a stale panel without changing it must not undo a newer choice from elsewhere.
    public func importPanel(_ panel: SourcePanelSettings, for scope: SourcePreferenceScope, changedFrom before: SourcePanelSettings? = nil) {
        if let order = panel.order, order != before?.order { setDriveOrder(order, for: scope) }
        if let hide = panel.hideFast, hide != before?.hideFast { setHideFast(hide, for: scope) }
    }

    public func setDriveOrder(_ order: SourceDriveOrder?, for scope: SourcePreferenceScope) {
        write(order?.encoded, field: .driveOrder, scope: scope)
    }

    public func driveOrder(for scope: SourcePreferenceScope) -> SourceDriveOrder? {
        guard let key = sourceKey(.driveOrder, scope), let data = cloud.data(forKey: key), data.count <= 256,
              let summary = String(data: data, encoding: .utf8) else { return nil }
        return SourceDriveOrder(summary)
    }

    public func setHideFast(_ value: Bool?, for scope: SourcePreferenceScope) {
        write(value.map { Data([$0 ? 1 : 0]) }, field: .hideFast, scope: scope)
    }

    public func hideFast(for scope: SourcePreferenceScope) -> Bool? {
        guard let key = sourceKey(.hideFast, scope), let data = cloud.data(forKey: key),
              data.count == 1, let byte = data.first, byte <= 1 else { return nil }
        return byte == 1
    }
}
