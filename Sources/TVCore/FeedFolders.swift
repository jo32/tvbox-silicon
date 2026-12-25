import Foundation

/// The picker follows the OPML folder already saved with each feed, not a new subscription hierarchy.
/// A group keeps the original feed order and the total of its displayed feeds' cached unread counts.
public enum FeedFolders {
    public struct Group: Identifiable, Sendable {
        public let folder: String?
        public let feeds: [FeedSubscription]
        public let unread: Int

        /// Keep folder paths (which can be long or private) out of the saved display setting. Nil is
        /// distinct from an OPML folder whose actual name is "Ungrouped".
        public var id: String {
            folder.map { "folder-" + PluginChecksum.sha256(Data($0.utf8)) } ?? "ungrouped"
        }
    }

    public static func groups(feeds: [FeedSubscription]) -> [Group] {
        var order: [String] = []
        var named: [String: [FeedSubscription]] = [:]
        var ungrouped: [FeedSubscription] = []
        for feed in feeds {
            guard let folder = feed.folder else { ungrouped.append(feed); continue }
            if named[folder] == nil { order.append(folder) }
            named[folder, default: []].append(feed)
        }
        func group(_ folder: String?, _ feeds: [FeedSubscription]) -> Group {
            Group(folder: folder, feeds: feeds, unread: unread(feeds: feeds))
        }
        var result = order.map { group($0, named[$0, default: []]) }
        if !ungrouped.isEmpty { result.append(group(nil, ungrouped)) }
        return result
    }

    /// Subscriptions imported from a saved list may have missing or invalid cached counts.
    public static func unread(feeds: [FeedSubscription]) -> Int {
        feeds.reduce(0) { total, feed in
            let (sum, overflow) = total.addingReportingOverflow(max(0, feed.unread ?? 0))
            return overflow ? Int.max : sum
        }
    }

    public static let collapsedKey = "feed.collapsedFolders.v1"
    public static let maximumRemembered = 200

    /// Keep only known group IDs, most recently collapsed first. Opening a different filter must
    /// not forget state belonging to a group that is merely outside that filter.
    public static func knownCollapsed(_ saved: [String], among groups: [Group]) -> [String] {
        let valid = Set(groups.map(\.id))
        var seen = Set<String>()
        var result: [String] = []
        for id in saved where valid.contains(id) && seen.insert(id).inserted {
            result.append(id)
            if result.count == maximumRemembered { break }
        }
        return result
    }

    public static func load(defaults: UserDefaults, among groups: [Group]) -> [String] {
        knownCollapsed(defaults.stringArray(forKey: collapsedKey) ?? [], among: groups)
    }

    /// Persistence is only a device-local display preference in the open profile's existing defaults.
    /// No subscriptions, article read state, or backup/sync data are changed.
    public static func toggle(_ id: String, collapsed: [String], among groups: [Group], defaults: UserDefaults) -> [String] {
        guard groups.contains(where: { $0.id == id }) else { return collapsed }
        var result = knownCollapsed(collapsed, among: groups)
        if result.contains(id) {
            result.removeAll { $0 == id }
        } else {
            result.insert(id, at: 0)
        }
        result = Array(result.prefix(maximumRemembered))
        defaults.set(result, forKey: collapsedKey)
        return result
    }
}
