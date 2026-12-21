import Foundation

/// A saved song or cached comic chapter on its way out of the app: the file on disk (or the chapter's page files,
/// packed into a CBZ when written) and the name it should have. Cached videos never leave the app (no export,
/// share sheet, save panel or Files folder), so there is no way to make one for a video.
public struct CachedExport: Identifiable, Sendable, Hashable {
    /// One page of a chapter being packed: its file and its name inside the archive.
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

    /// The cached chapters among `items`, each packed as a CBZ of its pages in reading order. A chapter whose
    /// page files are gone is left out rather than exported empty.
    @MainActor
    static func chapters(_ items: [ComicDownload], comicTitle: String, in library: ComicDownloadLibrary) -> [CachedExport] {
        items.compactMap { item in
            guard item.status == .completed, !item.pages.isEmpty else { return nil }
            let folder = ComicDownloadPaths.chapterFolder(library.root, comic: item.comic, chapter: item.chapter)
            let entries = item.pages.indices.compactMap { index -> Entry? in
                let file = ComicDownloadPaths.page(folder, index)
                guard FileManager.default.fileExists(atPath: file.path) else { return nil }
                return Entry(source: file, name: String(format: "%04d.%@", index + 1, pageExtension(file)))
            }
            guard entries.count == item.pages.count else { return nil }
            let title = item.chapter.isEmpty ? comicTitle : comicTitle + " - " + item.title
            return CachedExport(source: folder, filename: name(title) + ".cbz", entries: entries)
        }
    }

    /// A cached page's kind from its first bytes: pages are stored without an extension.
    static func pageExtension(_ file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file),
              let head = try? handle.read(upToCount: 16), head.count >= 4 else { return "img" }
        let bytes = [UInt8](head)
        if bytes.starts(with: [0xFF, 0xD8]) { return "jpg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if bytes.starts(with: [0x52, 0x49, 0x46, 0x46]), head.count >= 12,
           [UInt8](head[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if bytes.starts(with: [0x42, 0x4D]) { return "bmp" }
        if head.count >= 12, [UInt8](head[4..<8]) == [0x66, 0x74, 0x79, 0x70] { return "avif" }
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
        // The save panel has already asked about replacing it.
        try? FileManager.default.removeItem(at: target)
        if let entries = item.entries {
            try pack(entries, to: target)
        } else {
            try FileManager.default.copyItem(at: item.source, to: target)
        }
    }

    /// A CBZ is a zip of page pictures, stored uncompressed (they are already compressed) and streamed a chunk
    /// at a time, so a long chapter never sits whole in memory. Each page is read twice: once for its CRC and
    /// size, which the local header carries, then copied through.
    static func pack(_ entries: [CachedExport.Entry], to target: URL) throws {
        _ = FileManager.default.createFile(atPath: target.path, contents: nil)
        let out = try FileHandle(forWritingTo: target)
        defer { try? out.close() }
        var central = Data()
        var offset: UInt64 = 0
        for entry in entries {
            let (crc, size) = try checksum(entry.source)
            let name = Data(entry.name.utf8)
            var header = Data()
            header.appendLE(UInt32(0x0403_4B50)); header.appendLE(UInt16(20)); header.appendLE(UInt16(0x0800))
            header.appendLE(UInt16(0)); header.appendLE(UInt16(0)); header.appendLE(UInt16(0x21))
            header.appendLE(crc); header.appendLE(UInt32(size)); header.appendLE(UInt32(size))
            header.appendLE(UInt16(name.count)); header.appendLE(UInt16(0)); header.append(name)
            try out.write(contentsOf: header)
            let input = try FileHandle(forReadingFrom: entry.source)
            while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try out.write(contentsOf: chunk)
            }
            try? input.close()
            var record = Data()
            record.appendLE(UInt32(0x0201_4B50)); record.appendLE(UInt16(20)); record.appendLE(UInt16(20))
            record.appendLE(UInt16(0x0800)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0))
            record.appendLE(UInt16(0x21)); record.appendLE(crc)
            record.appendLE(UInt32(size)); record.appendLE(UInt32(size))
            record.appendLE(UInt16(name.count)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0))
            record.appendLE(UInt16(0)); record.appendLE(UInt16(0)); record.appendLE(UInt32(0))
            record.appendLE(UInt32(offset)); record.append(name)
            central.append(record)
            offset += UInt64(header.count) + size
        }
        try out.write(contentsOf: central)
        var end = Data()
        end.appendLE(UInt32(0x0605_4B50)); end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count)); end.appendLE(UInt16(entries.count))
        end.appendLE(UInt32(central.count)); end.appendLE(UInt32(offset)); end.appendLE(UInt16(0))
        try out.write(contentsOf: end)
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
