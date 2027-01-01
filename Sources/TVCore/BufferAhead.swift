import Foundation

/// Settings › Playback › Buffer Ahead (#7218, #6700, #1522, #6231): how many minutes of the playing video are fetched
/// ahead of where it plays. Automatic keeps what each engine does by itself (about a minute and a half, in memory).
/// A number of minutes is fetched to DISK, never to memory: the bytes ahead wait in files in Caches (`BufferAheadDisk`)
/// and are read back as playback gets there. A skip of a few tens of seconds forward or back then plays at once and a
/// slow source has minutes of slack, while the app's memory stays where it was. Files the repackager reads (MKV and
/// the like, on every engine) and cloud-drive files go through `CloudByteStream`; HLS streams through `HLSProxy`.
/// The files go when the video stops, and at the next launch after a quit.
public enum BufferAhead {
    public static let key = "player.bufferAhead"
    /// Minutes; 0 is Automatic.
    public static let choices = [0, 1, 3, 5, 10]

    /// The chosen minutes, 0 for Automatic.
    public static func minutes(_ defaults: UserDefaults = .standard) -> Int {
        let value = defaults.integer(forKey: key)
        return choices.contains(value) ? value : 0
    }

    /// The chosen time ahead in seconds, 0 for Automatic.
    public static var seconds: Double { Double(minutes()) * 60 }

    /// The most every buffered video together may keep on disk: the limit chosen in Settings, else this device's own.
    public static var diskCap: Int64 { diskCap(for: capGigabytes()) }

    /// Settings › Playback › Buffer Storage Limit (#11014), in gigabytes; 0 is this device's own limit.
    public static let capKey = "player.bufferAheadCap"
    public static var capChoices: [Int] {
        #if os(tvOS)
        return [0, 1, 2, 5]
        #else
        return [0, 1, 2, 5, 10]
        #endif
    }

    /// The chosen limit in gigabytes, 0 for the device's own.
    public static func capGigabytes(_ defaults: UserDefaults = .standard) -> Int {
        let value = defaults.integer(forKey: capKey)
        return capChoices.contains(value) ? value : 0
    }

    /// The bytes a choice of `capChoices` stands for.
    public static func diskCap(for gigabytes: Int) -> Int64 {
        gigabytes > 0 && capChoices.contains(gigabytes) ? Int64(gigabytes) << 30 : standardDiskCap
    }

    /// "Default (2 GB)", "5 GB".
    public static func capLabel(_ gigabytes: Int, language: String? = nil) -> String {
        let size = ByteCountFormatter.string(fromByteCount: diskCap(for: gigabytes), countStyle: .binary)
        return gigabytes > 0 && capChoices.contains(gigabytes) ? size : L10n.text("Default (%@)", size, language: language)
    }

    /// The limit unless another is chosen. Apple TV has little storage and no way to see what fills it, so it gets
    /// the least; iOS follows the room the phone has left (#11531).
    public static var standardDiskCap: Int64 {
        #if os(tvOS)
        return 768 << 20
        #elseif os(macOS)
        return 4 << 30
        #else
        return capAtLaunch
        #endif
    }

    #if os(iOS)
    /// Read once: asked for each buffer and each time Settings draws, and the buffers themselves change the room left.
    private static let capAtLaunch = standardDiskCap(freeSpace: BufferAheadDisk.room())
    #endif

    /// The iOS limit by the room left on the disk: a phone short on storage gets a smaller default than the
    /// full 2 GB, one with room to spare keeps it, and an unreadable volume takes the middle tier. Only the
    /// default follows the room; a limit the viewer chose themselves stands (`diskCap(for:)`).
    static func standardDiskCap(freeSpace: Int64?) -> Int64 {
        guard let freeSpace else { return 1 << 30 }
        if freeSpace >= (32 << 30) { return 2 << 30 }
        if freeSpace >= (12 << 30) { return 1 << 30 }
        return 512 << 20
    }

    /// A buffer never leaves less than this free on the disk.
    static let freeMargin: Int64 = 1 << 30

    /// Settings' note under the row.
    public static func note(cap: Int64 = BufferAhead.diskCap, language: String? = nil) -> String {
        L10n.text("With Buffer Ahead set to a number of minutes, that much of the playing video is downloaded ahead into storage, not memory: a short skip forward or back plays at once, and a slow source pauses less. It uses up to %@ of storage, deleted when the video stops.",
                  ByteCountFormatter.string(fromByteCount: cap, countStyle: .binary), language: language)
    }

    /// Deletes a dead process's buffer files now, for Settings › Clear Local Cache: leftovers of a quit or crash
    /// otherwise waited for the next video to open, counted as Other on the storage card meanwhile. A buffer this
    /// process (or another running copy) is using is kept, as the launch sweep keeps it.
    public static func removeLeftovers() { BufferAheadDisk.shared.removeLeftovers() }

    /// "Automatic", "3 min".
    public static func label(_ minutes: Int, language: String? = nil) -> String {
        minutes == 0 ? L10n.text("Automatic", language: language) : L10n.text("%lld min", minutes, language: language)
    }

    /// Bytes `seconds` of a video at `bytesPerSecond` take, in whole `unit`s, at least one.
    static func units(seconds: Double, bytesPerSecond: Double, unit: Int) -> Int {
        guard seconds > 0, bytesPerSecond.isFinite, bytesPerSecond > 0, unit > 0 else { return 0 }
        return max(1, Int((seconds * bytesPerSecond / Double(unit)).rounded(.up)))
    }
}

/// The disk room the buffers ahead share (`BufferAhead.diskCap`), and the folder they live in. A buffer asks for room
/// as it opens and gives it back as it closes; a buffer that gets less than it asked for simply reaches less far.
final class BufferAheadDisk: @unchecked Sendable {
    static let shared = BufferAheadDisk()
    private let lock = NSLock()
    private var reserved: Int64 = 0
    /// Overridable for tests.
    var cap: Int64 { capOverride ?? BufferAhead.diskCap }
    var capOverride: Int64?
    var freeSpace: () -> Int64? = { BufferAheadDisk.room() }

    let folder: URL = URL.cachesDirectory.appending(path: "BufferAhead", directoryHint: .isDirectory)
    /// Leftovers of a run that quit while playing are cleared once per launch, before the first buffer opens.
    private lazy var swept: Void = { removeLeftovers() }()

    /// Deletes what an earlier run left, once per launch; called as any video opens, Automatic or not, so a buffer cut
    /// off by a quit or crash doesn't stay behind after the setting went back to Automatic.
    func sweep() { lock.withLock { _ = swept } }

    /// Up to `wanted` bytes of room, within the cap and the disk's free space; 0 when there is none.
    func reserve(_ wanted: Int64) -> Int64 {
        lock.withLock { _ = swept }
        let free = freeSpace().map { max(0, $0 - BufferAhead.freeMargin) } ?? 0
        return lock.withLock {
            let granted = max(0, min(wanted, cap - reserved, free))
            reserved += granted
            return granted
        }
    }

    func release(_ bytes: Int64) {
        guard bytes > 0 else { return }
        lock.withLock { reserved = max(0, reserved - bytes) }
    }

    var inUse: Int64 { lock.withLock { reserved } }

    /// A new file's name: `<pid>-<uuid>.<kind>`, so a sweep knows whose it is.
    func newFile(_ kind: String) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "\(getpid())-\(UUID().uuidString).\(kind)")
    }

    /// A new folder for one stream's segments.
    func newFolder() -> URL {
        let url = newFile("hls")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Deletes what another process left: one that quit or was killed while it played. A second copy of the app still
    /// running (a Mac) keeps its own.
    func removeLeftovers() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            guard let dash = name.firstIndex(of: "-"), let pid = Int32(name[..<dash]) else {
                try? FileManager.default.removeItem(at: folder.appending(path: name)); continue
            }
            if pid == getpid() || kill(pid, 0) == 0 || errno == EPERM { continue }
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    static func room() -> Int64? {
        let folder = URL.cachesDirectory
        #if os(tvOS)
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
        #else
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        #endif
    }
}

/// One stream's chunks kept on disk (`BufferAhead`), in fixed slots of one file: the file never grows past its slots,
/// and a chunk written when they are all taken replaces the one least likely to be read again, the farthest behind
/// the player, else the farthest ahead. Used from one actor at a time (`CloudByteStream`), so it has no lock.
final class DiskChunks: @unchecked Sendable {
    let chunkSize: Int
    let capacity: Int
    private let file: URL
    private var descriptor: Int32
    private let granted: Int64
    private var slots: [Int: (slot: Int, count: Int)] = [:]
    private var free: [Int]

    /// Nil when the disk has no room for at least `fewest` chunks.
    init?(chunkSize: Int, slots wanted: Int, fewest: Int = 4, disk: BufferAheadDisk = .shared) {
        let granted = disk.reserve(Int64(wanted) * Int64(chunkSize))
        let count = Int(granted / Int64(chunkSize))
        guard count >= fewest else { disk.release(granted); return nil }
        let file = disk.newFile("chunks")
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard descriptor >= 0 else { disk.release(granted); return nil }
        // Only whole slots are kept; the rest of the grant goes back.
        let kept = Int64(count) * Int64(chunkSize)
        disk.release(granted - kept)
        self.chunkSize = chunkSize; self.file = file; self.descriptor = descriptor
        self.granted = kept
        self.disk = disk
        capacity = count
        free = Array((0..<count).reversed())
    }
    private let disk: BufferAheadDisk

    deinit { close() }

    var count: Int { slots.count }
    func has(_ index: Int) -> Bool { slots[index] != nil }
    func size(_ index: Int) -> Int? { slots[index]?.count }

    func read(_ index: Int) -> Data? {
        guard descriptor >= 0, let entry = slots[index] else { return nil }
        var data = Data(count: entry.count)
        let got = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, entry.count, off_t(entry.slot) * off_t(chunkSize)) }
        guard got == entry.count else { slots[index] = nil; free.append(entry.slot); return nil }
        return data
    }

    /// Keeps chunk `index`; false when it isn't worth a slot (every slot holds one nearer `reading`) or the write failed.
    @discardableResult
    func write(_ index: Int, _ data: Data, reading: Int) -> Bool {
        guard descriptor >= 0, !data.isEmpty, data.count <= chunkSize else { return false }
        if slots[index] != nil { return true }
        if free.isEmpty {
            guard let victim = victim(for: index, reading: reading), let entry = slots.removeValue(forKey: victim) else { return false }
            free.append(entry.slot)
        }
        let slot = free.removeLast()
        let put = data.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, data.count, off_t(slot) * off_t(chunkSize)) }
        guard put == data.count else { free.append(slot); return false }
        slots[index] = (slot, data.count)
        return true
    }

    /// The chunk to give up for `index`: the farthest behind the player, else the farthest ahead when that is farther
    /// than `index` itself.
    func victim(for index: Int, reading: Int) -> Int? {
        if let behind = slots.keys.filter({ $0 < reading - 1 }).min() { return behind }
        guard let farthest = slots.keys.max(), farthest > index else { return nil }
        return farthest
    }

    func removeAll() {
        for entry in slots.values { free.append(entry.slot) }
        slots.removeAll()
    }

    /// Deletes the file and gives its room back; nothing is read or written after.
    func close() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
        slots.removeAll(); free.removeAll()
        try? FileManager.default.removeItem(at: file)
        disk.release(granted)
    }
}
