import Foundation

/// A source's name as shown (#8607): subscriptions often name a source after its file ("红果短剧.yxjs",
/// "半糖直播.py"), and the extension says nothing a viewer needs — the engine is already known from how it runs.
/// Only the known source-file extensions come off, and only when a name is left without them.
public enum SourceName {
    private static let extensions = ["py", "js", "json", "m3u", "m3u8", "yxjs", "yxpy", "jar"]

    public static func shown(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let dot = trimmed.lastIndex(of: ".") else { return name }
        let suffix = trimmed[trimmed.index(after: dot)...].lowercased()
        guard extensions.contains(suffix) else { return name }
        let stem = String(trimmed[..<dot]).trimmingCharacters(in: .whitespaces)
        return stem.isEmpty ? name : stem
    }
}
