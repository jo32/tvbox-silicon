import Foundation

/// A read-only account of one successful subscription refresh that changed its TV sources.
public struct SubscriptionChangeRecord: Codable, Equatable, Identifiable, Sendable {
    public struct Source: Codable, Equatable, Identifiable, Sendable {
        public let key: String
        public let name: String
        public let fields: [String]
        public var id: String { key }

        public init(key: String, name: String, fields: [String] = []) {
            self.key = key
            self.name = name
            self.fields = fields
        }
    }

    public let id: UUID
    public let date: Date
    public let beforeCount: Int
    public let afterCount: Int
    public let added: [Source]
    public let modified: [Source]
    public let removed: [Source]
    public let publicConfigurationChanged: Bool

    public init(id: UUID = UUID(), date: Date, beforeCount: Int, afterCount: Int,
                added: [Source], modified: [Source], removed: [Source], publicConfigurationChanged: Bool) {
        self.id = id
        self.date = date
        self.beforeCount = beforeCount
        self.afterCount = afterCount
        self.added = added
        self.modified = modified
        self.removed = removed
        self.publicConfigurationChanged = publicConfigurationChanged
    }

    public var hasSourceChanges: Bool { !added.isEmpty || !modified.isEmpty || !removed.isEmpty }

    /// Compares parsed configuration by source key. Source order and live playlists are outside this feature.
    public static func compare(_ old: Subscription, with new: Subscription, date: Date = .now) -> Self? {
        let oldByKey = Dictionary(old.sites.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let newByKey = Dictionary(new.sites.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let added = new.sites.compactMap { site -> Source? in
            guard oldByKey[site.key] == nil else { return nil }
            return Source(key: site.key, name: site.name)
        }
        let removed = old.sites.compactMap { site -> Source? in
            guard newByKey[site.key] == nil else { return nil }
            return Source(key: site.key, name: site.name)
        }
        let modified = new.sites.compactMap { site -> Source? in
            guard let previous = oldByKey[site.key] else { return nil }
            let fields = Set(previous.raw.keys).union(site.raw.keys).filter { previous.raw[$0] != site.raw[$0] }.sorted()
            guard !fields.isEmpty else { return nil }
            return Source(key: site.key, name: site.name, fields: fields)
        }
        let oldPublic = old.raw.filter { $0.key != "sites" && $0.key != "lives" }
        let newPublic = new.raw.filter { $0.key != "sites" && $0.key != "lives" }
        let publicChanged = oldPublic != newPublic
        guard !added.isEmpty || !removed.isEmpty || !modified.isEmpty || publicChanged else { return nil }
        return Self(date: date, beforeCount: old.sites.count, afterCount: new.sites.count,
                    added: added, modified: modified, removed: removed,
                    publicConfigurationChanged: publicChanged)
    }

    /// Applies the feature's fixed retention limits, keeping newest records first.
    public static func retained(_ records: [Self], now: Date = .now) -> [Self] {
        Array(records.filter { now.timeIntervalSince($0.date) < 30 * 24 * 60 * 60 }
            .sorted { $0.date > $1.date }
            .prefix(20))
    }
}
