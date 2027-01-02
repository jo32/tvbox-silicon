import Foundation
import Observation

/// How each source has been answering lately. Search leaves a failing source out, and the source
/// lists mark it, until it answers again or its cooldown ends; it stays listed and opens as usual.
/// A source is identified by its subscription and original key, so its record survives re-imports and merges.
@MainActor @Observable public final class SourceHealth {
    /// Kept as rows of `LookupDatabase` (`source_health`); build 82 and earlier kept `Caches/source-health.json`.
    public static let shared = SourceHealth(database: LookupDatabase.shared)

    public enum Status: Sendable {
        /// Not asked yet, or not since its record expired.
        case unknown
        case healthy
        /// Slow on average, or failed lately without reaching a cooldown.
        case unstable
        /// Failed repeatedly; left out of search until the cooldown ends or it answers.
        case failing
    }

    struct Record: Codable, Equatable {
        var failures = 0
        var lastSuccess: Date?
        var lastFailure: Date?
        var cooldownUntil: Date?
        /// Seconds per answer, smoothed.
        var latency: Double?
    }

    /// Two failures in a row start a cooldown of 30 minutes; each further failure doubles it, up to 6 hours.
    static let firstCooldown: TimeInterval = 30 * 60
    static let longestCooldown: TimeInterval = 6 * 3600
    /// Answers slower than this on average mark a source unstable.
    static let slowAnswer: Double = 8
    /// A record nobody updated for a week says nothing about the source today.
    static let expiry: TimeInterval = 7 * 86400

    /// Not observed: it changes with every answer a source gives, and a view reading one source's status was drawn
    /// again at each of the hundreds of answers a search or a check brings. Views watch `statusChanges` /
    /// `coolingChanges` instead, which move only when a status or a cooldown actually changes.
    @ObservationIgnored private(set) var records: [String: Record] = [:]
    /// Counts the times sources started or ended a cooldown, at most twice a second. `records` changes with every
    /// answer a source gives, and the Sources page's "not responding" counts, which watch this instead, were drawn
    /// again for every subscription at each of the hundreds of answers a search or a check brings (#7428).
    private(set) var coolingChanges = 0
    /// The same, for a source's `Status` (or its cooldown's end) changing: what `status`, `pausedUntil` and
    /// `failedRepeatedly` are read against, so an answer that only refreshes a latency or a success time — most
    /// answers — redraws nothing that shows a status.
    public private(set) var statusChanges = 0
    /// Bumps at once (not throttled) when what the search page's chips show changes: a source entering or leaving
    /// the warning states (`unstable`/`failing`), or its cooldown's end moving. A first success
    /// (`unknown` -> `healthy`) shows no chip change and does not bump it. The chips' cache keys on this
    /// (`SearchSourceItemsCache`), so it must be exact where `statusChanges` may lag half a second.
    @ObservationIgnored public private(set) var revision = 0
    /// Which of the throttled counts a pending flush owes.
    @ObservationIgnored private var pendingCooling = false
    @ObservationIgnored private var pendingStatus = false
    /// When each source in a cooldown may be asked again, by key; read by `failing`.
    @ObservationIgnored private var cooldowns: [String: Date] = [:]
    @ObservationIgnored private var coolingTask: Task<Void, Never>?
    /// Where the records are kept: rows of `source_health` (`LookupDatabase`), dates in seconds since 2001 as `Date`
    /// keeps them; nil keeps them in memory only.
    private let database: Database?
    /// Records changed since the last save: only their rows are written.
    @ObservationIgnored private var changed = Set<String>()
    private var saveTask: Task<Void, Never>?

    /// `file`: a database file to keep the records in, of `LookupDatabase`'s kind; nil keeps them in memory only.
    public convenience init(file: URL?) {
        self.init(database: file.flatMap { LookupDatabase.open(url: $0) })
    }

    /// Reads the records someone updated in the last `expiry`: once, when the source lists or search first ask.
    init(database: Database?, now: Date = Date()) {
        self.database = database
        guard let database else { return }
        let cutoff = now.addingTimeInterval(-Self.expiry).timeIntervalSinceReferenceDate
        func date(_ row: Database.Row, _ column: Int) -> Date? { row.isNull(column) ? nil : Date(timeIntervalSinceReferenceDate: row.double(column)) }
        let rows = try? database.read { db in
            try db.query("SELECT key, failures, last_success, last_failure, cooldown_until, latency FROM source_health WHERE latest > ?", [.real(cutoff)]) { row in
                (row.string(0) ?? "", Record(failures: row.int(1), lastSuccess: date(row, 2), lastFailure: date(row, 3), cooldownUntil: date(row, 4),
                                             latency: row.isNull(5) ? nil : row.double(5)))
            }
        }
        records = Dictionary(rows ?? [], uniquingKeysWith: { first, _ in first })
        syncCooldowns()
    }

    public nonisolated static func key(origin: URL, sourceKey: String) -> String { origin.absoluteString + "|" + sourceKey }
    nonisolated static func key(_ site: Site, origin: URL) -> String { key(origin: site.origin(or: origin), sourceKey: site.sourceKey) }

    public func status(_ site: Site, origin: URL, now: Date = Date()) -> Status {
        _ = statusChanges
        return status(of: records[Self.key(site, origin: origin)], now: now)
    }

    private func status(of record: Record?, now: Date) -> Status {
        guard let record else { return .unknown }
        if let until = record.cooldownUntil, until > now { return .failing }
        if let last = [record.lastSuccess, record.lastFailure].compactMap({ $0 }).max(), now.timeIntervalSince(last) > Self.expiry { return .unknown }
        if record.failures > 0 || (record.latency ?? 0) > Self.slowAnswer { return .unstable }
        return record.lastSuccess == nil ? .unknown : .healthy
    }

    /// Seconds the source has taken to answer lately; nil when it hasn't been asked in a week or is failing now (#6368).
    public func responseSeconds(_ site: Site, origin: URL, now: Date = Date()) -> Double? {
        switch status(site, origin: origin, now: now) {
        case .healthy, .unstable: records[Self.key(site, origin: origin)]?.latency
        case .unknown, .failing: nil
        }
    }

    /// When the source last answered, well or badly; nil when it never has. What sources_list
    /// reports as last_checked_at, so an unknown health can be told apart from a source
    /// nobody has asked lately (#11925).
    public func lastChecked(_ site: Site, origin: URL) -> Date? {
        guard let record = records[Self.key(site, origin: origin)] else { return nil }
        return [record.lastSuccess, record.lastFailure].compactMap { $0 }.max()
    }

    /// `items` with the quickest first, and the ones without a time after them; equals keep the order they were in (#6368).
    public nonisolated static func quickestFirst<Item>(_ items: [Item], seconds: [Double?]) -> [Item] {
        zip(items, seconds).enumerated().sorted { a, b in
            let x = a.element.1 ?? .infinity, y = b.element.1 ?? .infinity
            return x != y ? x < y : a.offset < b.offset
        }.map { $0.element.0 }
    }

    /// Whether the source is failing (`status` is `.failing`). A view reading it is drawn again only when
    /// `coolingChanges` moves, not at every answer.
    public func failing(_ site: Site, origin: URL, now: Date = Date()) -> Bool {
        _ = coolingChanges
        return cooldowns[Self.key(site, origin: origin)].map { $0 > now } ?? false
    }

    /// Whether search leaves this source out for now. A retry of the unavailable sources still asks it.
    public func paused(_ site: Site, origin: URL, now: Date = Date()) -> Bool {
        pausedUntil(site, origin: origin, now: now) != nil
    }

    /// When a paused source joins search again; nil when it is not paused. Read against `statusChanges`, which a
    /// cooldown starting, ending or being extended moves.
    public func pausedUntil(_ site: Site, origin: URL, now: Date = Date()) -> Date? {
        _ = statusChanges
        return records[Self.key(site, origin: origin)]?.cooldownUntil.flatMap { $0 > now ? $0 : nil }
    }

    /// Whether the source's latest answers were failures, at least two in a row, cooldown over or not. Crossing
    /// two starts a cooldown, so `statusChanges` covers it.
    public func failedRepeatedly(_ site: Site, origin: URL) -> Bool {
        _ = statusChanges
        return (records[Self.key(site, origin: origin)]?.failures ?? 0) >= 2
    }

    /// Records one answer from a source: `error` nil for success. Cancellations, and failures that
    /// are this device's rather than the source's, change nothing.
    public func record(_ site: Site, origin: URL, seconds: Double, error: Error?, now: Date = Date()) {
        let key = Self.key(site, origin: origin)
        guard let error else {
            update(key, now: now) { record in
                record.failures = 0; record.cooldownUntil = nil; record.lastSuccess = now
                // A plugin's first answer includes preparing its runtime, minutes on a cold JVM:
                // it counts as merely slow, and no single answer outweighs the history.
                record.latency = record.latency.map { $0 * 0.7 + min(seconds, 2 * Self.slowAnswer) * 0.3 } ?? min(seconds, Self.slowAnswer)
            }
            return
        }
        guard Self.counts(error) else { return }
        recordFailure(key: key, now: now)
    }

    /// A failure found after the source answered, such as a stream that will not play.
    public func recordFailure(key: String, now: Date = Date()) {
        update(key, now: now) { record in
            record.failures += 1; record.lastFailure = now
            if record.failures >= 2 {
                let delay = min(Self.longestCooldown, Self.firstCooldown * pow(2, Double(record.failures - 2)))
                record.cooldownUntil = now.addingTimeInterval(delay)
            }
        }
    }

    nonisolated static func counts(_ error: Error) -> Bool {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return false }
        // The device being offline says nothing about any source (#2863): don't cool them all down.
        if let code = (error as? URLError)?.code, [.notConnectedToInternet, .dataNotAllowed].contains(code) { return false }
        // The plugin runtime turning a caller away is this device's queue, not the source.
        return !PluginQueue.isBusy(error)
    }

    /// The records of a subscription's sources, moved to its new address (#982). A newer record there stays.
    public func moveOrigin(from old: URL, to new: URL) {
        let prefix = old.absoluteString + "|"
        let moved = records.filter { $0.key.hasPrefix(prefix) }
        guard !moved.isEmpty else { return }
        for (key, record) in moved {
            records[key] = nil
            changed.insert(key)
            let target = new.absoluteString + "|" + String(key.dropFirst(prefix.count))
            if records[target] == nil { records[target] = record; changed.insert(target) }
        }
        syncCooldowns()
        revision &+= 1
        statusChanges &+= 1
        scheduleSave()
    }

    private func syncCooldowns() {
        cooldowns = records.compactMapValues(\.cooldownUntil)
        coolingChanges += 1
    }

    /// Counts a cooldown or status change after a short pause, so a search where many sources answer draws the
    /// counts and dots a few times, not once per source.
    private func noteChange(cooling: Bool, status: Bool) {
        guard cooling || status else { return }
        pendingCooling = pendingCooling || cooling
        pendingStatus = pendingStatus || status
        guard coolingTask == nil else { return }
        coolingTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.flushCoolingChanges()
        }
    }

    /// Counts pending cooldown/status changes now (tests).
    func flushCoolingChanges() {
        guard let task = coolingTask else { return }
        task.cancel()
        coolingTask = nil
        if pendingCooling { coolingChanges += 1 }
        if pendingStatus { statusChanges += 1 }
        pendingCooling = false; pendingStatus = false
    }

    private func update(_ key: String, now: Date = Date(), _ change: (inout Record) -> Void) {
        let before = records[key]
        var record = before ?? Record()
        change(&record)
        records[key] = record
        let was = cooldowns[key].map { $0 > now } ?? false, cools = record.cooldownUntil.map { $0 > now } ?? false
        cooldowns[key] = record.cooldownUntil
        // A cooldown starting again after one that ran out counts as a change too.
        let statusBefore = status(of: before, now: now), statusAfter = status(of: record, now: now)
        noteChange(cooling: was != cools,
                   status: statusBefore != statusAfter || before?.cooldownUntil != record.cooldownUntil)
        // The chips show a warning dot for `unstable`/`failing` and leave a paused source out; only a change
        // to that, or to when the pause ends, is a new revision for their cache.
        func warned(_ status: Status) -> Bool { status == .unstable || status == .failing }
        if warned(statusBefore) != warned(statusAfter) || before?.cooldownUntil != record.cooldownUntil {
            revision &+= 1
        }
        changed.insert(key)
        scheduleSave()
    }

    /// Writes after a short pause, so a search across many sources saves once.
    private func scheduleSave() {
        guard database != nil, saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            self.saveTask = nil
            self.save()
        }
    }

    /// Queues the changed records' rows, written off the main actor, and the removal of those nobody updated for
    /// `expiry`. A write that fails is tried again with the next save.
    func save(now: Date = Date()) {
        guard let database, !changed.isEmpty else { return }
        func value(_ date: Date?) -> Database.Value { date.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null }
        let rows = changed.map { key in
            (key, records[key].map { record -> [Database.Value] in
                let latest = [record.lastSuccess, record.lastFailure, record.cooldownUntil].compactMap { $0 }.max()?.timeIntervalSinceReferenceDate ?? -.greatestFiniteMagnitude
                return [.text(key), .init(record.failures), value(record.lastSuccess), value(record.lastFailure), value(record.cooldownUntil),
                        record.latency.map(Database.Value.real) ?? .null, .real(latest)]
            })
        }
        changed = []
        let cutoff = now.addingTimeInterval(-Self.expiry).timeIntervalSinceReferenceDate
        database.writeLater({ db in
            for (key, row) in rows {
                guard let row else { try db.execute("DELETE FROM source_health WHERE key = ?", [.text(key)]); continue }
                try db.execute("""
                    INSERT OR REPLACE INTO source_health(key, failures, last_success, last_failure, cooldown_until, latency, latest)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, row)
            }
            try db.execute("DELETE FROM source_health WHERE latest <= ?", [.real(cutoff)])
        }, failed: { [weak self] _ in
            let keys = rows.map(\.0)
            Task { @MainActor in self?.changed.formUnion(keys) }
        })
    }

    /// Waits for the queued writes (tests).
    func flush() { _ = try? database?.read { _ in } }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
