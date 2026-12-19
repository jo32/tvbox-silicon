import CryptoKit
import Foundation
import Network

/// Bytes already read by an on-demand player, shared by AVPlayer, mpv and AetherEngine.
/// Nothing is downloaded here. An HTTP reader validates the resource before opening a handle;
/// unvalidated resources stay in bounded memory. Cache failures are always a miss.
public final class MediaPlaybackCache: @unchecked Sendable {
    public static let shared = MediaPlaybackCache()
    public static let rootName = "YingxiaPlayback-v1"
    public static var defaultRoot: URL { URL.cachesDirectory.appending(path: rootName, directoryHint: .isDirectory) }
    public static let choicesWiFi = [0, 150, 300, 500, 750, 1024, 2048, 4096, 6144, 10240]
    public static let choicesCellular = choicesWiFi + [20480]
    public static let wifiKey = "player.mediaCache.wifiMegabytes"
    public static let cellularKey = "player.mediaCache.cellularMegabytes"
    static let chunkSize = 1 << 20
    static let memoryLimit = 16 << 20
    static let freeMargin: Int64 = 1 << 30

    enum Connection: Sendable { case wifi, cellular, unavailable }
    fileprivate final class HandleValidity: @unchecked Sendable {
        private let lock = NSLock()
        private var current = true
        var isValid: Bool { lock.withLock { current } }
        func invalidate() { lock.withLock { current = false } }
    }
    public struct Handle: Sendable {
        fileprivate let resource: String
        fileprivate let generation: UInt64
        fileprivate let length: Int64
        fileprivate let persistent: Bool
        fileprivate let validity: HandleValidity
    }
    private struct Span: Codable { var lower: Int; var upper: Int }
    private struct MemoryChunk { var bytes: Data; var spans: [Span]; var used: UInt64 }
    private struct Entry { let spans: [Span]; let bytes: Int; let used: Double }
    private let root: URL
    private let defaults: UserDefaults
    private let connection: @Sendable () -> Connection
    private let freeSpace: @Sendable (URL) -> Int64?
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var memory: [String: MemoryChunk] = [:]
    private var memoryBytes = 0
    private var clock: UInt64 = 0
    private var database: Database?
    private var diskAttempted = false
    private var diskBytes: Int64 = 0
    private static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE chunks(resource TEXT NOT NULL, position INTEGER NOT NULL, spans BLOB NOT NULL,
            bytes INTEGER NOT NULL, used REAL NOT NULL, PRIMARY KEY(resource, position)) WITHOUT ROWID;
        CREATE INDEX chunks_used ON chunks(used);
        """)]

    init(root: URL = MediaPlaybackCache.defaultRoot, defaults: UserDefaults = .standard,
         connection: (@Sendable () -> Connection)? = nil, freeSpace: (@Sendable (URL) -> Int64?)? = nil) {
        self.root = root; self.defaults = defaults
        self.connection = connection ?? { PlaybackCacheNetwork.shared.current }
        self.freeSpace = freeSpace ?? { url in
            let values = try? FileManager.default.attributesOfFileSystem(forPath: url.deletingLastPathComponent().path)
            return (values?[.systemFreeSize] as? NSNumber)?.int64Value
        }
        if connection == nil { _ = PlaybackCacheNetwork.shared.current }
        // The disabled default never creates a cache directory or database.
        if FileManager.default.fileExists(atPath: root.appending(path: "index.sqlite").path) {
            _ = disk()
        }
    }

    public var wifiMegabytes: Int {
        get { setting(Self.wifiKey, choices: Self.choicesWiFi) }
        set { set(newValue, key: Self.wifiKey, choices: Self.choicesWiFi) }
    }
    public var cellularMegabytes: Int {
        get { setting(Self.cellularKey, choices: Self.choicesCellular) }
        set { set(newValue, key: Self.cellularKey, choices: Self.choicesCellular) }
    }
    public var enabled: Bool { limit > 0 }
    /// Wait only when configured: a restored setting must not miss the monitor's first path update.
    public func prepare() async {
        guard wifiMegabytes > 0 || cellularMegabytes > 0 else { return }
        await PlaybackCacheNetwork.shared.firstPath()
    }
    private func setting(_ key: String, choices: [Int]) -> Int {
        let value = defaults.integer(forKey: key)
        return choices.contains(value) ? value : 0
    }
    private var limit: Int64 {
        let wifi = wifiMegabytes, cellular = cellularMegabytes
        guard wifi > 0 || cellular > 0 else { return 0 }
        switch connection() {
        case .wifi: return Int64(wifi) << 20
        case .cellular: return Int64(cellular) << 20
        case .unavailable: return 0
        }
    }
    private func set(_ value: Int, key: String, choices: [Int]) {
        lock.withLock {
            defaults.set(choices.contains(value) ? value : 0, forKey: key)
            generation &+= 1
            memory.removeAll(); memoryBytes = 0
            let maximum = Int64(max(wifiMegabytes, cellularMegabytes)) << 20
            if maximum == 0 { clearDisk() } else { prune(to: maximum) }
        }
    }

    /// A validated response's identity includes the complete URL and all credential-bearing headers.
    /// Only their digest reaches disk; changing users, signed links or file versions cannot share bytes.
    public func open(url: URL, headers: [String: String], length: Int64, validator: String?) -> Handle? {
        guard enabled, length > 0, Self.remote(url) else { return nil }
        let fields = headers.map { [$0.key.lowercased(), $0.value] }.sorted { $0.lexicographicallyPrecedes($1) }
        guard Set(fields.map { $0[0] }).count == fields.count else { return nil }
        let fieldsData = (try? JSONEncoder().encode(fields)) ?? Data()
        let version = validator.flatMap { $0.isEmpty ? nil : $0 }
        let identity = [url.absoluteString, String(length), version ?? UUID().uuidString, fieldsData.base64EncodedString()]
        guard let bytes = try? JSONEncoder().encode(identity) else { return nil }
        let resource = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return lock.withLock { Handle(resource: resource, generation: generation, length: length, persistent: version != nil, validity: HandleValidity()) }
    }
    static func remote(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        return host != "localhost" && !host.hasSuffix(".localhost") && host != "::1" && host != "[::1]"
            && host != "0.0.0.0" && !host.hasPrefix("127.")
    }

    /// Returns a covered prefix, never bytes from a hole. Callers already support short HTTP reads.
    public func data(for handle: Handle, at offset: Int64, count: Int) -> Data? {
        guard offset >= 0, offset < handle.length, count > 0 else { return nil }
        return lock.withLock {
            let budget = limit
            guard budget > 0, handle.generation == generation, handle.validity.isValid else { return nil }
            trimMemory(to: Int(min(Int64(Self.memoryLimit), budget)))
            prune(to: budget)
            let position = offset / Int64(Self.chunkSize), start = Int(offset % Int64(Self.chunkSize))
            let name = fileName(handle.resource, position)
            let wanted = min(count, Self.chunkSize - start, Int(min(handle.length - offset, Int64(Self.chunkSize))))
            clock &+= 1
            if var chunk = memory[name], let end = covered(chunk.spans, from: start, count: wanted) {
                chunk.used = clock; memory[name] = chunk
                return chunk.bytes.subdata(in: start..<end)
            }
            guard handle.persistent, let database, let entry = entry(handle.resource, position, database),
                  let end = covered(entry.spans, from: start, count: wanted) else { return nil }
            do {
                let file = try FileHandle(forReadingFrom: root.appending(path: name))
                defer { try? file.close() }
                try file.seek(toOffset: UInt64(start))
                guard let data = try file.read(upToCount: end - start), data.count == end - start else {
                    erase(handle.resource, position, bytes: entry.bytes); return nil
                }
                let now = Date().timeIntervalSince1970
                if now - entry.used > 30 {
                    _ = try? database.write { db in try db.execute("UPDATE chunks SET used = ? WHERE resource = ? AND position = ?",
                        [.real(now), .text(handle.resource), .integer(position)]) }
                }
                return data
            } catch { erase(handle.resource, position, bytes: entry.bytes); return nil }
        }
    }

    /// Stores only delivered bytes. Sparse chunks track coverage separately, so seeks never fill gaps with zeroes.
    public func store(_ data: Data, for handle: Handle, at offset: Int64) {
        guard offset >= 0, offset < handle.length, !data.isEmpty, Int64(data.count) <= handle.length - offset else { return }
        lock.withLock {
            let budget = limit
            guard budget > 0, handle.generation == generation, handle.validity.isValid else { return }
            let memoryBudget = Int(min(Int64(Self.memoryLimit), budget))
            var consumed = 0
            while consumed < data.count {
                let at = offset + Int64(consumed), position = at / Int64(Self.chunkSize)
                let start = Int(at % Int64(Self.chunkSize)), count = min(data.count - consumed, Self.chunkSize - start)
                let bytes = data.subdata(in: consumed..<consumed + count), name = fileName(handle.resource, position)
                keepMemory(bytes, name: name, at: start, budget: memoryBudget)
                if handle.persistent, let free = freeSpace(root), free >= Self.freeMargin + Int64(Self.chunkSize), let database = disk() {
                    let old = entry(handle.resource, position, database)
                    var spans = old?.spans ?? []
                    spans = merged(spans, adding: Span(lower: start, upper: start + count))
                    let size = max(old?.bytes ?? 0, start + count)
                    // Leave room for the SQLite index as well as the data files.
                    guard spans.count <= 128 else { consumed += count; continue }
                    prune(to: max(0, budget - Int64(size)), keeping: name)
                    do {
                        let url = root.appending(path: name)
                        if !FileManager.default.fileExists(atPath: url.path) {
                            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                            // A purged data file loses its old coverage too.
                            spans = [Span(lower: start, upper: start + count)]
                        }
                        let file = try FileHandle(forWritingTo: url)
                        defer { try? file.close() }
                        try file.seek(toOffset: UInt64(start)); try file.write(contentsOf: bytes)
                        let encoded = try JSONEncoder().encode(spans)
                        try database.write { db in
                            try db.execute("INSERT OR REPLACE INTO chunks(resource, position, spans, bytes, used) VALUES (?, ?, ?, ?, ?)",
                                [.text(handle.resource), .integer(position), .blob(encoded), .init(size), .real(Date().timeIntervalSince1970)])
                        }
                        diskBytes += Int64(size - (old?.bytes ?? 0))
                    } catch { erase(handle.resource, position, bytes: old?.bytes ?? 0) }
                }
                consumed += count
            }
            prune(to: budget)
        }
    }

    /// Disk bytes, including the index and leftovers from interrupted writes, as the storage card counts them.
    public var size: Int64 {
        lock.withLock {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return 0 }
            var total: Int64 = 0
            while let url = files.nextObject() as? URL {
                if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
            }
            return total
        }
    }
    public func clear() {
        lock.withLock { generation &+= 1; memory.removeAll(); memoryBytes = 0; clearDisk() }
    }
    /// Prevents a response or source that changed version from writing through an already issued handle.
    func invalidate(_ handle: Handle) { lock.withLock { handle.validity.invalidate() } }
    private func clearDisk() {
        database = nil; diskBytes = 0; diskAttempted = false
        try? FileManager.default.removeItem(at: root)
    }
    private func disk() -> Database? {
        if diskAttempted { return database }
        diskAttempted = true
        database = try? Database(url: root.appending(path: "index.sqlite"), disposable: true, migrations: Self.migrations)
        if let database {
            diskBytes = Int64((try? database.read { try $0.scalar("SELECT sum(bytes) FROM chunks") }) ?? 0)
            // Every write is under this lock: unindexed chunk files are safely removable after a crash.
            let live = Set((try? database.read { try $0.query("SELECT resource, position FROM chunks") { ($0.string(0) ?? "") + "-" + String($0.int(1)) } }) ?? [])
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
                where !name.hasPrefix("index.sqlite") && !live.contains(name) { try? FileManager.default.removeItem(at: root.appending(path: name)) }
        }
        return database
    }
    private func fileName(_ resource: String, _ position: Int64) -> String { resource + "-" + String(position) }
    private func entry(_ resource: String, _ position: Int64, _ database: Database) -> Entry? {
        try? database.read { db in
            try db.query("SELECT spans, bytes, used FROM chunks WHERE resource = ? AND position = ?", [.text(resource), .integer(position)]) { row -> Entry? in
                guard let bytes = row.data(0), let spans = try? JSONDecoder().decode([Span].self, from: bytes),
                      spans.allSatisfy({ $0.lower >= 0 && $0.upper > $0.lower && $0.upper <= Self.chunkSize }) else { return nil }
                return Entry(spans: spans, bytes: row.int(1), used: row.double(2))
            }.first ?? nil
        }
    }
    private func erase(_ resource: String, _ position: Int64, bytes: Int) {
        if let database, (try? database.write({ try $0.execute("DELETE FROM chunks WHERE resource = ? AND position = ?", [.text(resource), .integer(position)]) })) != nil {
            diskBytes = max(0, diskBytes - Int64(bytes))
        }
        try? FileManager.default.removeItem(at: root.appending(path: fileName(resource, position)))
    }
    private func prune(to budget: Int64, keeping: String? = nil) {
        let budget = max(0, budget - max(8 << 20, budget / 128))
        guard diskBytes > budget, let database else { return }
        while diskBytes > budget {
            let entries = (try? database.read { try $0.query("SELECT resource, position, bytes FROM chunks ORDER BY used LIMIT 64") {
                (resource: $0.string(0) ?? "", position: Int64($0.int(1)), bytes: $0.int(2))
            } }) ?? []
            var removed = false
            for value in entries where diskBytes > budget && fileName(value.resource, value.position) != keeping {
                let before = diskBytes
                erase(value.resource, value.position, bytes: value.bytes)
                removed = removed || diskBytes < before
            }
            if !removed { break }
        }
    }
    private func covered(_ spans: [Span], from start: Int, count: Int) -> Int? {
        spans.first { $0.lower <= start && $0.upper > start }.map { min($0.upper, start + count) }
    }
    private func merged(_ spans: [Span], adding added: Span) -> [Span] {
        var result: [Span] = []
        for span in (spans + [added]).sorted(by: { $0.lower < $1.lower }) {
            if let last = result.last, last.upper >= span.lower { result[result.count - 1].upper = max(last.upper, span.upper) }
            else { result.append(span) }
        }
        return result
    }
    private func keepMemory(_ bytes: Data, name: String, at start: Int, budget: Int) {
        clock &+= 1
        var value = memory[name] ?? MemoryChunk(bytes: Data(), spans: [], used: clock)
        memoryBytes -= value.bytes.count
        let end = start + bytes.count
        if value.bytes.count < end { value.bytes.append(Data(count: end - value.bytes.count)) }
        value.bytes.replaceSubrange(start..<end, with: bytes)
        value.spans = merged(value.spans, adding: Span(lower: start, upper: end)); value.used = clock
        if value.spans.count > 128 { value.spans = [Span(lower: start, upper: end)] }
        memory[name] = value; memoryBytes += value.bytes.count
        trimMemory(to: budget)
    }
    private func trimMemory(to budget: Int) {
        while memoryBytes > budget, let oldest = memory.min(by: { $0.value.used < $1.value.used }) {
            memoryBytes -= oldest.value.bytes.count; memory[oldest.key] = nil
        }
    }
}

/// Unknown paths never borrow the Wi-Fi allowance. Hotspots and Low Data Mode use the traffic allowance.
private final class PlaybackCacheNetwork: @unchecked Sendable {
    static let shared = PlaybackCacheNetwork()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var value: MediaPlaybackCache.Connection = .unavailable
    private var initialized = false
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    var current: MediaPlaybackCache.Connection { lock.withLock { value } }
    func firstPath() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready = lock.withLock {
                    if initialized || Task.isCancelled { return true }
                    waiting[id] = continuation; return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: { lock.withLock { waiting.removeValue(forKey: id) }?.resume() }
    }
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let next: MediaPlaybackCache.Connection
            if path.status != .satisfied { next = .unavailable }
            else if path.isExpensive || path.isConstrained || path.usesInterfaceType(.cellular) { next = .cellular }
            else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) { next = .wifi }
            else { next = .unavailable }
            let pending = self.lock.withLock {
                self.value = next; self.initialized = true
                defer { self.waiting.removeAll() }
                return Array(self.waiting.values)
            }
            pending.forEach { $0.resume() }
        }
        monitor.start(queue: DispatchQueue(label: "tvbox.playback.cache.network", qos: .utility))
    }
}
