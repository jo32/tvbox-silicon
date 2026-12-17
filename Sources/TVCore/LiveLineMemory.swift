import Foundation

/// The live line a viewer switched to, remembered per channel so returning to it starts on the line that worked
/// (#7325). A playlist's first line is often an HTTP-FLV address that buffers without a picture on some devices,
/// while a later HLS line plays; asking the viewer to switch by hand on every visit is the bug.
///
/// Keyed by the channel's stable identity (source, group, name), never by its address: playlists renew their URLs.
/// Both the chosen line's address and its position are kept — the address survives a reorder of the lines, the
/// position survives a renewal that only changed hosts. Kept in the active profile's defaults, like the last channel.
public enum LiveLineMemory {
    private struct Entry: Codable {
        var scope: String
        var url: String
        var index: Int
    }

    /// The key in the profile's defaults.
    public static let key = "player.liveLines.v1"
    /// Newest channels kept; older ones start on their first line again.
    private static let limit = 400

    /// A channel's identity across line switches and address renewals.
    public static func scope(sourceID: String?, group: String, name: String) -> String {
        "\(sourceID ?? "")|\(group)|\(name)"
    }

    /// The line to start on for this channel, when one was remembered and is still among its lines.
    public static func startIndex(for scope: String, lines: [Channel], defaults: UserDefaults = .standard) -> Int? {
        guard lines.count > 1, let entry = load(defaults).first(where: { $0.scope == scope }) else { return nil }
        // Prefer the address: a reorder must not pick a different line that happens to share the index.
        if let byURL = lines.firstIndex(where: { $0.url.absoluteString == entry.url }) { return byURL }
        // A renewal can change the host while keeping the order; the index is a safe fallback then.
        return lines.indices.contains(entry.index) ? entry.index : nil
    }

    /// Remembers an explicitly chosen line; a channel with one line has nothing to remember.
    public static func remember(_ index: Int, of lines: [Channel], scope: String, defaults: UserDefaults = .standard) {
        guard lines.indices.contains(index), lines.count > 1 else { return }
        let entry = Entry(scope: scope, url: lines[index].url.absoluteString, index: index)
        var entries = load(defaults).filter { $0.scope != scope }
        entries.insert(entry, at: 0)
        save(Array(entries.prefix(limit)), defaults)
    }

    private static func load(_ defaults: UserDefaults) -> [Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    private static func save(_ entries: [Entry], _ defaults: UserDefaults) {
        if entries.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
