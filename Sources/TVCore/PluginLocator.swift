import Foundation
import Compression

/// The plugin itself failed (crashed, could not convert, hit an Android gap) rather than its site.
/// Another archive's version of the same spider may work with this source's configuration.
public struct PluginIncompatible: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

/// A spider class the source's plugin archive does not contain.
public struct PluginClassMissing: LocalizedError, Sendable {
    public let className: String
    public let message: String
    public var errorDescription: String? { message }

    /// The class named by a CatVod `ClassNotFoundException` for `com.github.catvod.spider.<Name>`.
    static func className(in detail: String) -> String? {
        guard let range = detail.range(of: "ClassNotFoundException: com.github.catvod.spider.") else { return nil }
        let name = detail[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        return name.isEmpty ? nil : String(name)
    }
}

extension Subscription {
    /// Every plugin archive the subscription names, most used first; merged sources name their own.
    public var pluginArchives: [URL] {
        var uses: [URL: Int] = [:]
        var order: [URL] = []
        for site in sites where site.runtime == .jar {
            guard let url = try? site.pluginURL(origin: site.origin(or: origin), fallback: site.spider(or: spiderURL)) else { continue }
            if uses[url] == nil { order.append(url) }
            uses[url, default: 0] += 1
        }
        for spider in [spiderURL] + sites.map({ $0.spider(or: spiderURL) }) {
            if let spider, uses[spider] == nil { uses[spider] = 0; order.append(spider) }
        }
        return order.enumerated().sorted { (uses[$0.element] ?? 0, -$0.offset) > (uses[$1.element] ?? 0, -$1.offset) }.map(\.element)
    }
}

/// Merged subscriptions often point every source at one shared spider archive that lacks most of
/// their classes, while other archives in the same subscription carry them. This finds the
/// archive that defines a class, so such sources run as they did in their original subscription.
public actor PluginLocator {
    public static let shared = PluginLocator()
    private var candidates: [URL] = []
    private var resolved: [String: URL] = [:]
    /// Archives that worked for a specific source after its own version crashed.
    private var sources: [String: URL] = [:]
    private var classes: [String: Set<String>] = [:]
    private var unreadable: Set<URL> = []
    private let indexFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.tvbox.yingxia/PluginClassIndex.json")

    public func use(_ archives: [URL]) {
        guard archives != candidates else { return }
        candidates = archives
        resolved = [:]
        sources = [:]
        if classes.isEmpty, let data = try? Data(contentsOf: indexFile),
           let saved = try? JSONDecoder().decode([String: [String]].self, from: data) {
            classes = saved.mapValues(Set.init)
        }
    }

    /// The archive already found for a class, so later requests skip the failing one.
    public func known(_ className: String) -> URL? { resolved[className] }

    /// The archive that worked for this source after the shared one's version crashed.
    public func known(source key: String) -> URL? { sources[key] }
    public func remember(source key: String, archive: URL) { sources[key] = archive }

    /// Other subscription archives that define the spider class, most used first.
    public func alternatives(containing className: String, excluding: Set<URL>, limit: Int, http: HTTPClient) async -> [URL] {
        var found: [URL] = []
        for url in candidates where !excluding.contains(url) && !unreadable.contains(url) && found.count < limit {
            if let names = await classNames(in: url, http: http), names.contains(className) { found.append(url) }
        }
        return found
    }

    /// The first subscription archive other than `excluding` that defines the spider class.
    public func archive(containing className: String, excluding: URL, http: HTTPClient) async -> URL? {
        if let url = resolved[className], url != excluding { return url }
        for url in candidates where url != excluding && !unreadable.contains(url) {
            guard let names = await classNames(in: url, http: http) else { continue }
            if names.contains(className) {
                resolved[className] = url
                Diagnostics.shared.record(.info, "plugin.locate", "class=\(className) archive=\(url.lastPathComponent)")
                return url
            }
        }
        return nil
    }

    private func classNames(in url: URL, http: HTTPClient) async -> Set<String>? {
        guard let data = try? await PluginDownloads.shared.data(at: url, http: http) else { unreadable.insert(url); return nil }
        let digest = PluginChecksum.sha256(data)
        if let known = classes[digest] { return known }
        let names = Self.spiderClasses(inArchive: data)
        classes[digest] = names
        if let encoded = try? JSONEncoder().encode(classes.mapValues { $0.sorted() }) {
            try? FileManager.default.createDirectory(at: indexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? encoded.write(to: indexFile, options: .atomic)
        }
        return names
    }

    /// Top-level `com.github.catvod.spider` classes named in the archive's DEX files, which are read a piece at a time:
    /// a plugin's DEX files unpack to tens of megabytes, and holding them whole ended the app on a 3 GB iPad when that
    /// much could not be allocated (07cf4d597c2a).
    static func spiderClasses(inArchive archive: Data, piece: Int = 1 << 18) -> Set<String> {
        var names = Set<String>()
        ZipArchive.forEach(in: archive, where: { $0.hasSuffix(".dex") }) { _, entry in
            var scan = SpiderClassScan()
            // A damaged file names nothing.
            if entry.read(piece: piece, { scan.add($0) }) { names.formUnion(scan.names) }
        }
        return names
    }
}

/// Finds spider class names in a DEX file handed over in pieces; a name may lie across two of them.
private struct SpiderClassScan {
    private static let prefix = Data("Lcom/github/catvod/spider/".utf8)
    /// The longest name looked for, with the ";" that ends it.
    private static let longest = 129
    private(set) var names = Set<String>()
    /// The end of what was read so far that may still begin a name.
    private var rest = Data()

    mutating func add(_ piece: UnsafeRawBufferPointer) {
        var window = rest
        window.append(contentsOf: piece)
        var cursor = window.startIndex
        while let match = window.range(of: Self.prefix, in: cursor..<window.endIndex) {
            let limit = min(window.endIndex, match.upperBound + Self.longest)
            guard let end = window[match.upperBound..<limit].firstIndex(of: UInt8(ascii: ";")) else {
                if limit == window.endIndex {
                    // Its end is in the next piece.
                    rest = Data(window[match.lowerBound...])
                    return
                }
                cursor = match.upperBound
                continue
            }
            if let name = String(data: window[match.upperBound..<end], encoding: .utf8),
               !name.isEmpty, !name.contains("/"), !name.contains("$") { names.insert(name) }
            cursor = match.upperBound
        }
        rest = Data(window[cursor...].suffix(Self.prefix.count - 1))
    }
}

/// Just enough ZIP reading for plugin archives, including ones disguised behind image or text bytes.
enum ZipArchive {
    static func entries(in archive: Data, where include: @escaping (String) -> Bool) -> [Data] {
        namedEntries(in: archive, where: include).map(\.data)
    }

    /// The archive's entries with their names, only the ones `include` passes when given (an entry not wanted is never
    /// inflated). Excel workbooks (MusicPlaylistFile) are read through this too.
    static func namedEntries(in archive: Data, where include: ((String) -> Bool)? = nil) -> [(name: String, data: Data)] {
        var found: [(name: String, data: Data)] = []
        forEach(in: archive, where: include) { name, entry in
            if let data = entry.data() { found.append((name, data)) }
        }
        return found
    }

    /// One file in an archive, still packed: valid only inside `forEach`'s `body`.
    struct Entry {
        fileprivate let method: Int
        fileprivate let packed: UnsafeBufferPointer<UInt8>
        /// Its unpacked size, as the archive gives it.
        fileprivate let length: Int

        /// The file unpacked whole; nil when it is damaged or packed in a way not read here.
        fileprivate func data() -> Data? {
            if method == 0 { return Data(packed) }
            guard method == 8, let source = packed.baseAddress else { return nil }
            var output = Data(count: length)
            let written = output.withUnsafeMutableBytes { target in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, length, source, packed.count, nil, COMPRESSION_ZLIB)
            }
            return written == length ? output : nil
        }

        /// Hands the unpacked file to `body` in order, at most `piece` bytes at a time. False when it is damaged or
        /// packed in a way not read here: what `body` was given is then not the file.
        func read(piece: Int, _ body: (UnsafeRawBufferPointer) -> Void) -> Bool {
            if method == 0 {
                var start = 0
                while start < packed.count {
                    let end = min(packed.count, start + piece)
                    body(UnsafeRawBufferPointer(UnsafeBufferPointer(rebasing: packed[start..<end])))
                    start = end
                }
                return true
            }
            guard method == 8, let source = packed.baseAddress else { return false }
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return false }
            defer { compression_stream_destroy(stream) }
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: piece)
            defer { buffer.deallocate() }
            stream.pointee.src_ptr = source
            stream.pointee.src_size = packed.count
            var written = 0
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = piece
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                guard status != COMPRESSION_STATUS_ERROR else { return false }
                let produced = piece - stream.pointee.dst_size
                written += produced
                guard written <= length else { return false }
                if produced > 0 { body(UnsafeRawBufferPointer(start: buffer, count: produced)) }
                if status == COMPRESSION_STATUS_END { return written == length }
                // Cut short: nothing more comes out of what there is.
                if produced == 0 { return false }
            }
        }
    }

    /// Calls `body` with each of the archive's files, only the ones `include` passes when given.
    static func forEach(in archive: Data, where include: ((String) -> Bool)? = nil, _ body: (String, Entry) -> Void) {
        // Read in place: copying a whole plugin jar into an array first doubled the memory it takes, and low-memory
        // iPads were killed making that copy while a search looked through the subscription's archives.
        archive.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func u16(_ at: Int) -> Int { at >= 0 && at + 1 < bytes.count ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : 0 }
            func u32(_ at: Int) -> Int { at >= 0 && at + 3 < bytes.count ? u16(at) | u16(at + 2) << 16 : 0 }
            // The end-of-central-directory record sits in the last 64 KiB plus its 22-byte header.
            var end = -1
            var position = bytes.count - 22
            while position >= max(0, bytes.count - 65_557) {
                if u32(position) == 0x0605_4b50 { end = position; break }
                position -= 1
            }
            guard end >= 0, let base = bytes.baseAddress else { return }
            let size = u32(end + 12), declared = u32(end + 16)
            // Bytes prepended to the archive shift every recorded offset by the same amount.
            let shift = end - size - declared
            var cursor = end - size
            for _ in 0..<u16(end + 10) {
                guard cursor >= 0, u32(cursor) == 0x0201_4b50 else { break }
                let method = u16(cursor + 10), compressed = u32(cursor + 20), length = u32(cursor + 24)
                let nameLength = u16(cursor + 28), extra = u16(cursor + 30), comment = u16(cursor + 32)
                let local = u32(cursor + 42) + shift
                let name = String(decoding: UnsafeBufferPointer(rebasing: bytes[min(bytes.count, cursor + 46)..<min(bytes.count, cursor + 46 + nameLength)]), as: UTF8.self)
                cursor += 46 + nameLength + extra + comment
                guard include?(name) ?? true, local >= 0, u32(local) == 0x0403_4b50, length > 0, length < 64 << 20 else { continue }
                let start = local + 30 + u16(local + 26) + u16(local + 28)
                guard start + compressed <= bytes.count else { continue }
                body(name, Entry(method: method, packed: UnsafeBufferPointer(start: base + start, count: compressed), length: length))
            }
        }
    }
}
