import Foundation
@preconcurrency import AVFoundation
import CoreGraphics

/// On-demand, in-memory cover frames for picked local videos. Never opens an HLS playlist,
/// remote volume or cloud-only placeholder, and never writes a frame to disk.
public actor LocalVideoThumbnails {
    public static let shared = LocalVideoThumbnails()

    public struct Request: Hashable, Sendable {
        public let profileID: String
        public let folderID: String
        public let file: CloudFile

        public init?(profileID: String, folderID: String?, file: CloudFile) {
            guard let folderID, file.kind == .video, file.artwork == nil,
                  ["mp4", "mov", "m4v"].contains((file.name as NSString).pathExtension.lowercased()) else { return nil }
            self.profileID = profileID; self.folderID = folderID; self.file = file
        }
    }

    private struct Key: Hashable {
        let request: Request
        let url: URL
        let modified: Date
        let size: Int
    }
    private struct Entry {
        let image: CGImage?
        let created: Date
        var cost: Int { image.map { $0.bytesPerRow * $0.height } ?? 0 }
    }

    private var cache: [Key: Entry] = [:]
    private var running: Set<Key> = []
    private let countLimit = 64
    private let byteLimit = 16 * 1024 * 1024

    public func image(for request: Request) async -> CGImage? {
        guard Incognito.remembers, !Task.isCancelled,
              let folder = LocalFolders.folder(id: request.folderID),
              let root = Self.rootURL(folder) else { return nil }
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        let singleFile = folder.isFile || (try? root.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        guard let url = Self.videoURL(request.file, in: root, singleFile: singleFile),
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, size > 0, let modified = values.contentModificationDate else { return nil }
        let key = Key(request: request, url: url, modified: modified, size: size)

        // Limit actual decoders, including repeated requests for the same file. A card that
        // leaves the screen cancels its wait; no detached generation continues on its behalf.
        let deadline = ContinuousClock.now + .seconds(12)
        while running.count >= 2 || running.contains(key) {
            guard ContinuousClock.now < deadline else { return nil }
            prune()
            if let entry = cache[key], Incognito.remembers { return entry.image }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return nil }
            guard Incognito.remembers, !Task.isCancelled else { return nil }
        }
        prune()
        if let entry = cache[key] { return entry.image }
        running.insert(key)
        defer { running.remove(key) }
        let image = await Self.frame(url)
        guard Incognito.remembers, !Task.isCancelled else { return nil }
        cache[key] = Entry(image: image, created: Date())
        prune()
        return image
    }

    private func prune() {
        let now = Date()
        // Retry an unreadable container after a minute, and discard old rendered frames.
        cache = cache.filter { now.timeIntervalSince($0.value.created) < ($0.value.image == nil ? 60 : 600) }
        var bytes = cache.values.reduce(0) { $0 + $1.cost }
        for (key, entry) in cache.sorted(by: { $0.value.created < $1.value.created }) {
            guard cache.count > countLimit || bytes > byteLimit else { break }
            cache[key] = nil; bytes -= entry.cost
        }
    }

    private static func rootURL(_ folder: LocalFolder) -> URL? {
        #if os(iOS)
        if folder.id == LocalFolders.documentsID { return URL.documentsDirectory }
        #endif
        // Resolve the existing permission without rewriting its bookmark or initiating a download.
        guard let bookmark = folder.bookmark else { return nil }
        var stale = false
        return try? LocalFolders.resolve(bookmark, stale: &stale)
    }

    static func videoURL(_ file: CloudFile, in root: URL, singleFile: Bool) -> URL? {
        guard root.isFileURL, file.kind == .video,
              ["mp4", "mov", "m4v"].contains((file.name as NSString).pathExtension.lowercased()) else { return nil }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        guard !file.id.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        if singleFile, file.id != "/" + root.lastPathComponent { return nil }
        let candidate = singleFile ? root : LocalFolders.place(file.id, in: root)
        let url = candidate.resolvingSymlinksInPath().standardizedFileURL
        let prefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        guard singleFile ? url == resolvedRoot : url.path.hasPrefix(prefix),
              url.pathExtension.lowercased() == (file.name as NSString).pathExtension.lowercased(),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .isUbiquitousItemKey]),
              info.isRegularFile == true, info.volumeIsLocal == true, info.isUbiquitousItem != true else { return nil }
        return url
    }

    /// Bound the decoder's output and time spent waiting, and prohibit opening references
    /// inside a movie that point to another file or to a network resource.
    private static func frame(_ url: URL) async -> CGImage? {
        var options: [String: Any] = [AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)]
        #if os(macOS)
        options[AVURLAssetShouldSupportAliasDataReferencesKey] = false
        #endif
        let asset = AVURLAsset(url: url, options: options)
        let decoder = AVAssetImageGenerator(asset: asset)
        decoder.appliesPreferredTrackTransform = true
        decoder.maximumSize = CGSize(width: 320, height: 320)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            decoder.cancelAllCGImageGeneration()
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            // A frame at the start always lies within a very short clip too.
            return try? await decoder.image(at: .zero).image
        } onCancel: {
            decoder.cancelAllCGImageGeneration()
        }
    }
}
