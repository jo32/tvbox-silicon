import Foundation

/// A saved song or cached comic chapter on its way out of the app: the file on disk (or the chapter's page files,
/// packed into a CBZ when written) and the name it should have. Cached videos never leave the app (no export,
/// share sheet, save panel or Files folder), so there is no way to make one for a video.
public struct CachedExport: Identifiable, Sendable, Hashable {
    /// One page of a chapter being packed: its file and its name inside the archive, without an extension;
    /// the writer adds the one the page's bytes call for.
    public struct Entry: Sendable, Hashable {
        public let source: URL
        public let name: String
        public init(source: URL, name: String) { self.source = source; self.name = name }
    }

    public let id: UUID
    /// The saved file; for a chapter, its folder (the pages are in `entries`).
    public let source: URL
    public let filename: String
    /// A chapter's pages to pack into the CBZ `filename` names; nil for a single saved file.
    public let entries: [Entry]?

    public init(id: UUID = UUID(), source: URL, filename: String, entries: [Entry]? = nil) {
        self.id = id; self.source = source; self.filename = filename; self.entries = entries
    }
}

public extension CachedExport {
    /// The saved copies among `items`, in the order given.
    @MainActor
    static func songs(_ items: [MusicDownload], in library: MusicDownloadLibrary) -> [CachedExport] {
        items.compactMap { item in
            guard let file = library.file(for: item) else { return nil }
            let suffix = file.pathExtension.isEmpty ? "m4a" : file.pathExtension
            return CachedExport(source: file, filename: name(item.track.title) + "." + suffix)
        }
    }

    /// The cached chapters among `items`, each packed as a CBZ of its pages in reading order. Only the
    /// completed chapters' metadata is snapshotted here, on the main actor; whether the page files are still
    /// there and what kind each page is are the writer's checks, off the main thread.
    @MainActor
    static func chapters(_ items: [ComicDownload], comicTitle: String, in library: ComicDownloadLibrary) -> [CachedExport] {
        items.compactMap { item in
            guard item.status == .completed, !item.pages.isEmpty else { return nil }
            let folder = ComicDownloadPaths.chapterFolder(library.root, comic: item.comic, chapter: item.chapter)
            let entries = item.pages.indices.map { index in
                Entry(source: ComicDownloadPaths.page(folder, index), name: String(format: "%04d", index + 1))
            }
            let title = item.chapter.isEmpty ? comicTitle : comicTitle + " - " + item.title
            return CachedExport(source: folder, filename: name(title) + ".cbz", entries: entries)
        }
    }

    /// A cached page's kind from its first bytes: pages are stored without an extension. Called by the
    /// writer, off the main thread.
    static func pageExtension(_ file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file),
              let head = try? handle.read(upToCount: 64), head.count >= 4 else { return "img" }
        let bytes = [UInt8](head)
        if bytes.starts(with: [0xFF, 0xD8]) { return "jpg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if bytes.starts(with: [0x52, 0x49, 0x46, 0x46]), head.count >= 12,
           [UInt8](head[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if bytes.starts(with: [0x42, 0x4D]) { return "bmp" }
        if head.count >= 12, [UInt8](head[4..<8]) == [0x66, 0x74, 0x79, 0x70] {
            return isoBrandExtension(head)
        }
        return "img"
    }

    /// HEIC, HEIF and AVIF all arrive in an ISO `ftyp` box; the brands inside say which. The major brand
    /// comes first, then the compatible brands, so a `mif1` file that also claims `heic` is named for the
    /// more specific kind.
    private static func isoBrandExtension(_ head: Data) -> String {
        let boxSize = head[0..<4].reduce(0) { ($0 << 8) | Int($1) }
        let end = min(head.count, max(12, boxSize))
        var brands: [String] = []
        var index = 8
        while index + 4 <= end {
            // The minor version sits between the major brand and the compatible brands.
            if index != 12 {
                brands.append(String(decoding: head[index..<index + 4], as: UTF8.self))
            }
            index += 4
        }
        if brands.contains(where: { $0 == "avif" || $0 == "avis" }) { return "avif" }
        let heic: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"]
        if brands.contains(where: heic.contains) { return "heic" }
        if brands.contains(where: { $0 == "mif1" || $0 == "mif2" || $0 == "msf1" }) { return "heif" }
        return "img"
    }

    /// A title as a file name everywhere the file may be copied to: no separators, Finder's hidden colon, or the
    /// characters SMB and Windows refuse. Long titles are cut short so the whole path stays under the system limit.
    static func name(_ text: String) -> String {
        var value = text
        for character in ["/", "\\", ":", "?", "%", "*", "|", "\"", "<", ">"] {
            value = value.replacingOccurrences(of: character, with: " ")
        }
        value = value.components(separatedBy: .controlCharacters).joined(separator: " ")
        while value.contains("  ") { value = value.replacingOccurrences(of: "  ", with: " ") }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix(".") { value.removeFirst() }
        while value.hasSuffix(".") { value.removeLast() }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { value = L10n.text("Offline Cache") }
        return String(value.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Files prepared for a share sheet, in a folder of their own that is removed once the sheet has gone.
public struct PreparedCachedExport: Identifiable, Sendable {
    public let id = UUID()
    public let urls: [URL]
    private let folder: URL?

    init(urls: [URL], folder: URL?) {
        self.urls = urls; self.folder = folder
    }

    public func cleanup() {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Copies saved songs out of the app, off the main thread.
public enum CachedExportWriter {
    /// Copies everything into a temporary folder, for a share sheet to read. The caller owns the folder through
    /// `PreparedCachedExport.cleanup()`.
    public static func prepare(_ items: [CachedExport]) async throws -> PreparedCachedExport {
        try await Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "Yingxia Export \(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                var taken = Set<String>()
                var urls: [URL] = []
                for item in items {
                    let target = folder.appending(path: unique(item.filename, at: folder, in: &taken))
                    try materialize(item, to: target)
                    urls.append(target)
                }
                return PreparedCachedExport(urls: urls, folder: folder)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }.value
    }

    /// Writes `items` into a folder the viewer picked, keeping their names and numbering any that clash.
    public static func export(_ items: [CachedExport], into folder: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            var taken = Set<String>()
            for item in items {
                try write(item, to: folder.appending(path: unique(item.filename, at: folder, in: &taken)))
            }
        }.value
    }

    /// Writes one item where the save panel put it.
    public static func export(_ item: CachedExport, to target: URL) async throws {
        try await Task.detached(priority: .userInitiated) { try write(item, to: target) }.value
    }

    static func write(_ item: CachedExport, to target: URL) throws {
        // Asked to save over the cached copy itself: it is already there.
        guard item.source.standardizedFileURL != target.standardizedFileURL else { return }
        if let entries = item.entries {
            try pack(entries, to: target)
        } else {
            // Copied beside the target first, then swapped in, so a failed copy leaves whatever was
            // already at the target (the save panel has asked about replacing it) untouched.
            let temporary = temporarySibling(of: target)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try FileManager.default.copyItem(at: item.source, to: temporary)
            try replace(target, with: temporary)
        }
    }

    /// A scratch file beside `target`, on the same volume, so swapping it in is a rename.
    static func temporarySibling(of target: URL) -> URL {
        target.deletingLastPathComponent()
            .appending(path: ".\(target.lastPathComponent).\(UUID().uuidString).tmp")
    }

    /// Puts `temporary` where `target` is, replacing what was there in one step.
    static func replace(_ target: URL, with temporary: URL) throws {
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: target)
        }
    }

    /// Why a chapter could not be packed. The one failure with no system error of its own: the archive
    /// would outgrow what a plain (non-ZIP64) zip can describe.
    enum PackError: LocalizedError {
        case archiveTooLarge
        var errorDescription: String? { "This chapter is too large to export as a CBZ file." }
    }

    /// The largest size or offset a ZIP32 field may carry: 0xFFFF_FFFF itself is the ZIP64 marker.
    static let zip32Limit: UInt64 = 0xFFFF_FFFE
    /// The most entries a ZIP32 archive may carry: 0xFFFF itself is the ZIP64 marker.
    static let zip32EntryLimit = 0xFFFE

    /// `value` as a ZIP32 field, checked before it is narrowed; anything past `limit` fails cleanly
    /// instead of wrapping. `limit` is a parameter so tests can simulate the overflow without a 4 GB page.
    static func zip32(_ value: UInt64, limit: UInt64 = zip32Limit) throws -> UInt32 {
        guard value <= limit, value <= zip32Limit else { throw PackError.archiveTooLarge }
        return UInt32(value)
    }

    /// `value` as a ZIP32 entry count, checked before it is narrowed.
    static func zip32Count(_ value: Int) throws -> UInt16 {
        guard value >= 0, value <= zip32EntryLimit else { throw PackError.archiveTooLarge }
        return UInt16(value)
    }

    /// A CBZ is a zip of page pictures, stored uncompressed (they are already compressed) and streamed a
    /// chunk at a time, so a long chapter never sits whole in memory. Each page is read twice: once for
    /// its CRC and size, which the local header carries, then copied through. The archive is packed into
    /// a scratch file beside the target and swapped in only once it is complete, so a failure — a page
    /// file gone, a size ZIP32 cannot carry — leaves whatever was at the target untouched.
    static func pack(_ entries: [CachedExport.Entry], to target: URL, limit: UInt64 = zip32Limit) throws {
        let count = try zip32Count(entries.count)
        let temporary = temporarySibling(of: target)
        defer { try? FileManager.default.removeItem(at: temporary) }
        _ = FileManager.default.createFile(atPath: temporary.path, contents: nil)
        let out = try FileHandle(forWritingTo: temporary)
        var central = Data()
        var offset: UInt64 = 0
        do {
            for entry in entries {
                guard FileManager.default.fileExists(atPath: entry.source.path) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let (crc, size) = try checksum(entry.source)
                let name = Data((entry.name + "." + CachedExport.pageExtension(entry.source)).utf8)
                guard name.count <= 0xFFFF else { throw PackError.archiveTooLarge }
                var header = Data()
                header.appendLE(UInt32(0x0403_4B50)); header.appendLE(UInt16(20)); header.appendLE(UInt16(0x0800))
                header.appendLE(UInt16(0)); header.appendLE(UInt16(0)); header.appendLE(UInt16(0x21))
                header.appendLE(crc)
                header.appendLE(try zip32(size, limit: limit)); header.appendLE(try zip32(size, limit: limit))
                header.appendLE(UInt16(name.count)); header.appendLE(UInt16(0)); header.append(name)
                var record = Data()
                record.appendLE(UInt32(0x0201_4B50)); record.appendLE(UInt16(20)); record.appendLE(UInt16(20))
                record.appendLE(UInt16(0x0800)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0))
                record.appendLE(UInt16(0x21)); record.appendLE(crc)
                record.appendLE(try zip32(size, limit: limit)); record.appendLE(try zip32(size, limit: limit))
                record.appendLE(UInt16(name.count)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0))
                record.appendLE(UInt16(0)); record.appendLE(UInt16(0)); record.appendLE(UInt32(0))
                record.appendLE(try zip32(offset, limit: limit)); record.append(name)
                let (next, overflow) = offset.addingReportingOverflow(UInt64(header.count) + size)
                guard !overflow else { throw PackError.archiveTooLarge }
                _ = try zip32(next, limit: limit)
                try out.write(contentsOf: header)
                let input = try FileHandle(forReadingFrom: entry.source)
                var copied: UInt64 = 0
                while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
                    copied += UInt64(chunk.count)
                    try out.write(contentsOf: chunk)
                }
                try? input.close()
                // The page changed under us between the two reads: the header would lie about it.
                guard copied == size else { throw CocoaError(.fileReadCorruptFile) }
                central.append(record)
                offset = next
            }
            var end = Data()
            end.appendLE(UInt32(0x0605_4B50)); end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
            end.appendLE(count); end.appendLE(count)
            end.appendLE(try zip32(UInt64(central.count), limit: limit))
            end.appendLE(try zip32(offset, limit: limit)); end.appendLE(UInt16(0))
            try out.write(contentsOf: central)
            try out.write(contentsOf: end)
            try out.close()
        } catch {
            try? out.close()
            throw error
        }
        try replace(target, with: temporary)
    }

    static func checksum(_ file: URL) throws -> (crc: UInt32, size: UInt64) {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var crc: UInt32 = 0xFFFF_FFFF
        var size: UInt64 = 0
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            size += UInt64(chunk.count)
            for byte in chunk {
                crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return (crc ^ 0xFFFF_FFFF, size)
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
        return crc
    }

    /// A share sheet only needs a name to show, so a file gets a hard link of that name beside the others: no second
    /// copy, and removing the link when the sheet closes leaves the cache be.
    static func materialize(_ item: CachedExport, to target: URL) throws {
        // A chapter has no single file to link: its CBZ is packed where the share sheet will read it.
        if item.entries != nil { try write(item, to: target); return }
        do {
            try FileManager.default.linkItem(at: item.source, to: target)
        } catch {
            try FileManager.default.copyItem(at: item.source, to: target)
        }
    }

    /// `name`, or "name (2)" and so on when another item already uses it, or the folder already has it.
    static func unique(_ name: String, at folder: URL, in taken: inout Set<String>) -> String {
        let url = URL(fileURLWithPath: name)
        let suffix = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var number = 1
        while true {
            let candidate = number == 1 ? name : suffix.isEmpty ? "\(base) (\(number))" : "\(base) (\(number)).\(suffix)"
            if !taken.contains(candidate.lowercased()),
               !FileManager.default.fileExists(atPath: folder.appending(path: candidate).path) {
                taken.insert(candidate.lowercased())
                return candidate
            }
            number += 1
        }
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) { append(UInt8(value & 0xFF)); append(UInt8(value >> 8)) }
    mutating func appendLE(_ value: UInt32) {
        appendLE(UInt16(value & 0xFFFF)); appendLE(UInt16(value >> 16))
    }
}
