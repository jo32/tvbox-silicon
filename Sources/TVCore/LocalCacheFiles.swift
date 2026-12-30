import Foundation

/// The files Settings › Local Cache › Clear Local Cache removes, by path: the media cache (`MediaCache`, artwork, danmaku,
/// episode lists, address mappings), the song cache (`MusicSongCache`), the comic reader's page cache (`MangaImages`), the
/// system URL cache (`URLCache.shared`, Cache.db and fsCachedData in Caches/<bundle id>), playback's leftover rescue
/// copies in tmp (`PlaybackRescue.removeLeftoverCopies`), Buffer Ahead's files in Caches/BufferAhead
/// (`BufferAhead.removeLeftovers` for a dead process's; a playing video's own go when it stops), the read-aloud voice
/// cache (Caches/NovelReadAloud), downloaded subtitles (Caches/SubtitleDownloads) and the intro/outro fingerprints
/// (`FingerprintSkipStore`, Caches/FingerprintSkip). The storage card counts these, and
/// only these, as Cache, so clearing empties that slice (#6426, #7861). Generated subtitle tracks (Caches/GeneratedSubtitles)
/// are kept: they take a long time to make again.
///
/// The rest of Caches and tmp is never cleared there and is counted as Other: on Apple TV, Caches is the only place the
/// system lets the app keep files, so it holds subscriptions, plugins, music scripts and more; tmp holds downloads,
/// remuxes and copies a player is reading.
public enum LocalCacheFiles {
    public static func clears(_ path: String, bundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        if path.contains("/Library/Caches/YingxiaMedia-v1/") || path.contains("/Library/Caches/YingxiaMusic-v1/")
            || path.contains("/com.tvbox.yingxia/MangaImages/")
            || path.contains("/Library/Caches/BufferAhead/")
            || path.contains("/Library/Caches/NovelReadAloud/")
            || path.contains("/Library/Caches/SubtitleDownloads/")
            || path.contains("/Library/Caches/FingerprintSkip/") { return true }
        if isRescueCopy(path) { return true }
        guard let bundleID, !bundleID.isEmpty, let range = path.range(of: "/Library/Caches/" + bundleID + "/") else { return false }
        let inside = path[range.upperBound...]
        return inside.hasPrefix("Cache.db") || inside.hasPrefix("fsCachedData/")
    }

    /// A leftover rescue copy in tmp, by the names `RelaySpool` makes (`rescue-<pid>-<UUID>.bin`, and the older
    /// `rescue-<UUID>.bin`): clearing removes the ones nothing is reading, so they count as Cache, not Other.
    /// One still being read, or another running process's, is kept by the clear and stays in the slice until
    /// it goes.
    private static func isRescueCopy(_ path: String) -> Bool {
        guard path.contains("/tmp/") else { return false }
        let name = (path as NSString).lastPathComponent
        guard name.hasPrefix("rescue-"), name.hasSuffix(".bin") else { return false }
        let body = name.dropFirst("rescue-".count).dropLast(4)
        if UUID(uuidString: String(body)) != nil { return true }
        guard let dash = body.firstIndex(of: "-"), let pid = Int32(body[..<dash]), pid > 0 else { return false }
        return UUID(uuidString: String(body[body.index(after: dash)...])) != nil
    }
}
