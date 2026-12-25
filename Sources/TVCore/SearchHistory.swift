import Foundation

/// A page's past searches, as "Recent Searches" offers them again: newest first, each once, twenty deep. Saved as
/// JSON in the open profile's defaults, one key per kind of search (`videoSearchHistory`, `musicSearchHistory`,
/// `liveSearchHistory`, `mangaSearchHistory`).
public enum SearchHistory {
    public static let limit = 20

    /// `history` with `text` in front, trimmed; blank text leaves it as it was.
    public static func adding(_ text: String, to history: [String]) -> [String] {
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return history }
        return Array(([keyword] + history.filter { $0 != keyword }).prefix(limit))
    }

    /// The defaults key for one source's own Recent Searches (#9380): a source's searches
    /// stay on that source's page instead of joining Global Search's list. Hashed, so the
    /// key names no subscription address.
    public static func siteKey(origin: URL, siteKey: String) -> String {
        "videoSearchHistory.site." + String(PluginChecksum.sha256(Data((origin.absoluteString + "|" + siteKey).utf8)).prefix(16))
    }

    public static func decode(_ data: Data) -> [String] { (try? JSONDecoder().decode([String].self, from: data)) ?? [] }
    public static func encode(_ history: [String]) -> Data { (try? JSONEncoder().encode(history)) ?? Data() }

    /// `history` without `text`, the rest keeping their order: the one search a viewer wants forgotten, not all of
    /// them (#5526).
    public static func removing(_ text: String, from history: [String]) -> [String] {
        history.filter { $0 != text }
    }
}
