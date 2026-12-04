import Foundation
import CoreGraphics

/// The viewer's own avatar picture (#4038), kept on this device in a file of the profile it belongs to.
/// The account's Telegram picture stays the fallback; this only replaces what the app draws.
public enum ProfileAvatar {
    static var root: URL {
        #if os(tvOS)
        // tvOS apps have no persistent Application Support; Caches is what they keep.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/Avatars", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/Avatars", directoryHint: .isDirectory)
        #endif
    }
    /// Posted after a picture is saved or removed, so every place that draws it loads it again.
    public static let changed = Notification.Name("ProfileAvatar.changed")

    public static func file(profileID: String) -> URL { root.appending(path: profileID + ".jpg") }

    /// The picked picture's data (JPEG, HEIC, PNG…) as a JPEG at most 512 pixels on its longer side;
    /// nil when it isn't an image.
    public static func prepare(_ data: Data) -> Data? { NovelBackgroundImage.prepare(data, maxPixels: 512) }

    public static func save(_ jpeg: Data, profileID: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try jpeg.write(to: file(profileID: profileID), options: .atomic)
        NotificationCenter.default.post(name: changed, object: profileID)
    }

    /// The saved picture, decoded; nil when the profile has none. Off the main thread by the caller.
    public static func load(profileID: String) -> CGImage? {
        guard let data = try? Data(contentsOf: file(profileID: profileID)) else { return nil }
        return NovelBackgroundImage.decode(data, maxPixels: 512)
    }

    public static func exists(profileID: String) -> Bool { FileManager.default.fileExists(atPath: file(profileID: profileID).path) }

    public static func remove(profileID: String) {
        try? FileManager.default.removeItem(at: file(profileID: profileID))
        NotificationCenter.default.post(name: changed, object: profileID)
    }
}
