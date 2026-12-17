import Foundation

/// The files Settings › Local Cache › Clear Local Cache removes, by path: the media cache (`MediaCache`, artwork, danmaku,
/// episode lists, address mappings), the song cache (`MusicSongCache`), the comic reader's page cache (`MangaImages`) and the system URL cache
/// (`URLCache.shared`, Cache.db and fsCachedData in Caches/<bundle id>). The storage card counts these, and only these,
/// as Cache, so clearing empties that slice (#6426).
///
/// The rest of Caches and tmp is never cleared there and is counted as Other: on Apple TV, Caches is the only place the
/// system lets the app keep files, so it holds subscriptions, plugins, music scripts and more; tmp holds downloads,
/// remuxes and copies a player is reading.
public enum LocalCacheFiles {
    public static func clears(_ path: String, bundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        if path.contains("/Library/Caches/YingxiaMedia-v1/") || path.contains("/Library/Caches/YingxiaMusic-v1/")
            || path.contains("/com.tvbox.yingxia/MangaImages/") { return true }
        guard let bundleID, !bundleID.isEmpty, let range = path.range(of: "/Library/Caches/" + bundleID + "/") else { return false }
        let inside = path[range.upperBound...]
        return inside.hasPrefix("Cache.db") || inside.hasPrefix("fsCachedData/")
    }
}
