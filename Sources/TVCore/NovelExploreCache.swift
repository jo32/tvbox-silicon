import Foundation

/// A book source's explore lists and each list's first page as last seen (#2121), so the Novels page has something to
/// show at once after a restart, while the source is asked again. Keyed by the source's revision: an updated source
/// never shows the old one's lists. In Caches, the oldest going first past `limit` files.
struct NovelExploreCache: Sendable {
    static let shared = NovelExploreCache(folder: URL.cachesDirectory.appending(path: "com.tvbox.yingxia/NovelExplore", directoryHint: .isDirectory))
    static let limit = 120
    let folder: URL

    private struct Kept<Value: Codable>: Codable {
        var revision: String
        var value: Value
    }
    private func file(_ name: String) -> URL { folder.appendingPathComponent(PluginChecksum.sha256(Data(name.utf8)) + ".json") }

    func read<Value: Codable>(_ name: String, revision: String, as type: Value.Type = Value.self) -> Value? {
        guard let data = try? Data(contentsOf: file(name)), let kept = try? JSONDecoder().decode(Kept<Value>.self, from: data),
              kept.revision == revision else { return nil }
        return kept.value
    }

    func write<Value: Codable>(_ value: Value, _ name: String, revision: String) {
        guard let data = try? JSONEncoder().encode(Kept(revision: revision, value: value)) else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(name), options: .atomic)
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > Self.limit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (old, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.limit * 3 / 4) { try? manager.removeItem(at: old) }
    }
}
