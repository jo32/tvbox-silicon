import Foundation

/// Live favorites exported by AngelLive (#7421), brought over to the installed plugins of the same platforms. AngelLive
/// writes either its own envelope (`{app, version, favorites: [{liveType, roomId, userId, userName, …}]}`) or a
/// SimpleLive list (`[{siteId, roomId, userName, face}]`). Rooms go only to the plugin they came from, whose room and
/// user ids these are.
public enum AngelLiveFavorites {
    static let largest = 8 << 20
    /// Favorites share one iCloud value, so one import stops here.
    static let most = 500

    struct Entry: Equatable, Sendable {
        var site: String
        var roomID: String
        var userID = ""
        var host = ""
        var title = ""
        var cover = ""
    }

    struct Backup: Equatable, Sendable {
        var entries: [Entry]
        /// Whether sites are plugin ids first (SimpleLive) rather than live types (AngelLive).
        var byPluginID: Bool
    }

    /// An installed plugin and the names a backup may give its platform.
    struct Target {
        var id: String
        var platform: LivePlatform
        var liveTypes: [String] = []
        var legacyIDs: [String] = []

        init(id: String, platform: LivePlatform, manifest: [String: JSONValue] = [:]) {
            self.id = id; self.platform = platform
            let names = { (value: JSONValue?) in (value?.array ?? []).map { LivePluginCatalog.text($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            liveTypes = names(manifest["liveTypes"])
            legacyIDs = names(manifest["sessionMigration"]?.object?["legacyPluginIds"])
        }
    }

    public struct Report: Equatable, Sendable {
        public var added = 0
        public var existing = 0
        /// Rooms whose platform has no installed plugin.
        public var missing = 0
        public var missingPlatforms: [String] = []
        /// Entries that couldn't be read or went past the limit.
        public var skipped = 0
    }

    static func read(_ data: Data) throws -> (backup: Backup, unreadable: Int) {
        let failure = TVError.unsupported(L10n.text("This isn't an AngelLive favorites backup."))
        guard data.count <= largest, let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw failure }
        let text = { (value: JSONValue?) in LivePluginCatalog.text(value).trimmingCharacters(in: .whitespacesAndNewlines) }
        let list: [JSONValue], simple: Bool
        if let object = json.object, let favorites = object["favorites"]?.array, (object["app"]?.string ?? "AngelLive") == "AngelLive" {
            list = favorites; simple = false
        } else if let array = json.array, array.contains(where: { $0.object?["siteId"] != nil }) {
            list = array; simple = true
        } else { throw failure }
        let entries = list.compactMap { value -> Entry? in
            guard let item = value.object else { return nil }
            let site = text(item[simple ? "siteId" : "liveType"]), room = text(item["roomId"])
            guard !site.isEmpty, !room.isEmpty, !room.contains("/") else { return nil }
            if simple { return Entry(site: site, roomID: room, host: text(item["userName"]), cover: text(item["face"])) }
            let cover = text(item["roomCover"])
            return Entry(site: site, roomID: room, userID: text(item["userId"]), host: text(item["userName"]), title: text(item["roomTitle"]),
                         cover: cover.isEmpty ? text(item["userHeadImg"]) : cover)
        }
        return (Backup(entries: entries, byPluginID: simple), list.count - entries.count)
    }

    static func target(_ site: String, in targets: [Target], byPluginID: Bool) -> LivePlatform? {
        let byID = targets.first { $0.id == site }, byType = targets.first { $0.liveTypes.contains(site) }
        return ((byPluginID ? byID ?? byType : byType ?? byID) ?? targets.first { $0.legacyIDs.contains(site) })?.platform
    }

    static func channels(_ backup: Backup, targets: [Target]) -> (channels: [Channel], report: Report) {
        var channels: [Channel] = [], report = Report()
        for entry in backup.entries {
            guard let platform = target(entry.site, in: targets, byPluginID: backup.byPluginID) else {
                report.missing += 1
                if !report.missingPlatforms.contains(entry.site) { report.missingPlatforms.append(entry.site) }
                continue
            }
            // Other schemes, file addresses among them, stay out of a list that may sync.
            let cover = LiveText.imageURL(entry.cover)?.scheme?.lowercased() == "https" ? entry.cover : nil
            var room = LiveRoom(platform: platform, roomID: entry.roomID, title: entry.title,
                                host: entry.host.isEmpty && entry.title.isEmpty ? entry.roomID : entry.host, cover: cover, online: 0, area: "")
            room.userID = entry.userID
            var channel = room.channel
            channel.sourceID = platform.source.id
            channels.append(channel)
        }
        return (channels, report)
    }

    /// Reads a backup file and adds its rooms to `favorites`.
    @MainActor public static func importBackup(_ file: URL, into favorites: Favorites, plugins: LivePlugins = .shared) async throws -> Report {
        let (backup, unreadable) = try await Task.detached(priority: .userInitiated) { () throws -> (Backup, Int) in
            let reached = file.startAccessingSecurityScopedResource()
            defer { if reached { file.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return try AngelLiveFavorites.read(try handle.read(upToCount: AngelLiveFavorites.largest + 1) ?? Data())
        }.value
        var targets: [Target] = []
        let installed = plugins.installed
        // Plugins restored or synced may have no files here yet (`LivePlugins.files`), and the manifest names their types.
        let manifests = await withTaskGroup(of: (Int, [String: JSONValue]).self) { group in
            for (index, record) in installed.enumerated() {
                group.addTask {
                    guard let folder = try? await plugins.files(record.pluginId),
                          let data = try? Data(contentsOf: folder.appending(path: "manifest.json")) else { return (index, [:]) }
                    return (index, (try? JSONDecoder().decode(JSONValue.self, from: data))?.object ?? [:])
                }
            }
            var found: [Int: [String: JSONValue]] = [:]
            for await (index, manifest) in group { found[index] = manifest }
            return found
        }
        for (index, record) in installed.enumerated() {
            targets.append(Target(id: record.pluginId, platform: LivePlatform(plugin: record), manifest: manifests[index] ?? [:]))
        }
        return add(channels(backup, targets: targets), unreadable: unreadable, to: favorites)
    }

    @MainActor static func add(_ found: (channels: [Channel], report: Report), unreadable: Int, to favorites: Favorites) -> Report {
        var report = found.report
        report.skipped += unreadable
        let result = favorites.addLive(found.channels, limit: most)
        report.added = result.added
        report.skipped += result.left
        report.existing = found.channels.count - result.added - result.left
        return report
    }
}
