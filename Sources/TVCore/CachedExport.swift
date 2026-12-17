import Foundation

/// A saved song on its way out of the app: the file on disk and the name it should have. Cached videos never leave
/// the app (no export, share sheet, save panel or Files folder), so there is no way to make one for a video.
public struct CachedExport: Identifiable, Sendable, Hashable {
    public let id: UUID
    /// The saved file.
    public let source: URL
    public let filename: String

    public init(id: UUID = UUID(), source: URL, filename: String) {
        self.id = id; self.source = source; self.filename = filename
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
        try FileManager.default.copyItem(at: item.source, to: target)
    }

    /// A share sheet only needs a name to show, so a file gets a hard link of that name beside the others: no second
    /// copy, and removing the link when the sheet closes leaves the cache be.
    static func materialize(_ item: CachedExport, to target: URL) throws {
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
