import Foundation

/// A portable copy of the viewer's settings and library, for moving between devices or keeping a copy.
/// Deliberately leaves out credentials: account sign-in, cloud-drive / AList / WebDAV / Emby
/// passwords and plugin scripts stay on the device they were added to. Settings are stored as JSON text
/// so this type needs no dependency on the assistant's `JSONValue` and stays a plain, stable archive.
public struct ConfigBackup: Codable, Sendable {
    /// Bump when the shape changes in a way older builds must reject rather than misread.
    public static let format = 1

    public struct Info: Codable, Sendable {
        public var app = "tvbox-silicon"
        public var format = ConfigBackup.format
        public var exportedAt = Date()
        public init() {}
    }

    public var info = Info()

    /// Setting id (from `AgentSettingsCatalog`) -> the setting's value as JSON text (`JSONValue.jsonText`).
    public var settings: [String: String] = [:]
    /// Subscriptions in merge order.
    public var subscriptions: [SubscriptionEntry] = []
    /// Text files added as subscriptions, by file name, as `ImportedFiles.syncedTexts` produces them.
    public var importedFiles: [String: String] = [:]
    /// Dandanplay-compatible danmaku servers in ask order.
    public var danmakuServers: [String] = []

    public var favorites: [FavoriteItem] = []
    public var followedShows: [FollowedShow] = []
    public var followedTitles: [FollowedTitle] = []
    public var history: [PlaybackHistoryEntry] = []

    /// Page layout: pinned, hidden and ordered sources, hidden live sources, the launch page and the
    /// per-source live-guide addresses.
    public var pinnedSources: [String] = []
    public var hiddenSources: [String] = []
    public var hiddenLiveSources: [String] = []
    public var sourceOrder: [String] = []
    public var guideAddresses: [String: String] = [:]
    public var launchSection: String?

    /// What a restore changed, shown to the viewer after importing a file.
    public struct Report: Sendable {
        public var settings = 0
        public var subscriptions = 0
        public var importedFiles = 0
        public var danmakuServers = 0
        public var favorites = 0
        public var followedShows = 0
        public var followedTitles = 0
        public var history = 0
        public var pageLayout = 0
        public var skippedSettings = 0
        public var invalidEntries = 0

        public init() {}

        /// Localized with the counts, so the exact wording stays in L10n.
        public var summaryKey: String {
            "Restored: settings, subscriptions and library items."
        }
    }

    public init() {}

    /// A backup this build cannot restore, with a message safe to show the viewer.
    public enum DecodeError: LocalizedError {
        case newerFormat
        public var errorDescription: String? {
            L10n.text("This backup was made by a newer version of the app and cannot be restored here.")
        }
    }

    /// Decodes an archive, rejecting a future format this build cannot read.
    public static func decode(_ data: Data) throws -> ConfigBackup {
        let backup = try JSONDecoder().decode(ConfigBackup.self, from: data)
        guard backup.info.format <= ConfigBackup.format else { throw DecodeError.newerFormat }
        return backup
    }

    /// Encode with sorted keys and no escaped slashes, so a backup is readable and diffable.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Helpers for restoring plain values through the same `adopt` paths iCloud sync uses, so a restored
/// list is deduplicated and ordered exactly as a merge between devices is.
public enum ConfigBackupMerge {
    /// Wraps keyed values as sync items. All share one stamp, so `adopt` keeps each existing item's place
    /// (it has a rank) and appends genuinely new ones after them.
    public static func items<Value: Sendable>(_ values: [String: Value]) -> [CloudSyncItem<Value>] {
        let now = Date()
        return values.map { CloudSyncItem(id: $0.key, value: $0.value, stamp: now) }
    }
}
