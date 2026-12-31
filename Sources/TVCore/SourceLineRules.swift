import Foundation
import Observation

/// How one source's cloud lines are listed (#7563): its own drive order, and whether its fast lines are left out. An empty
/// order keeps the source's.
public struct SourceLineRule: Codable, Equatable, Sendable {
    public var order: [PreferredCloudLine]
    public var hideFast: Bool

    public init(order: [PreferredCloudLine] = [], hideFast: Bool = false) { self.order = order; self.hideFast = hideFast }

    private enum CodingKeys: CodingKey { case order, hideFast }
    /// Drives as text, so one that a newer version added is skipped here instead of losing the rule.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        order = PreferredCloudLine.parseOrder(try values.decodeIfPresent(String.self, forKey: .order) ?? "")
        hideFast = try values.decodeIfPresent(Bool.self, forKey: .hideFast) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(PreferredCloudLine.encodeOrder(order), forKey: .order)
        try values.encode(hideFast, forKey: .hideFast)
    }
}

/// The sources with a rule of their own; every other one follows Settings › Playback. Saved with the library and synced per
/// source, so an order set on the phone is the Apple TV's too. The app never reads a source's own settings for it.
@MainActor @Observable public final class SourceLineRules {
    public private(set) var rules: [String: SourceLineRule]
    /// Called after a change here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    private let defaults: UserDefaults
    static let storageKey = "sourceLineRules.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rules = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([String: SourceLineRule].self, from: $0) } ?? [:]
    }

    /// The sites of one CatPawOpen bundle share its settings page, and so one rule.
    nonisolated static func key(_ site: Site, origin: URL) -> String {
        guard site.isCatPawOpen else { return SourceFolders.key(site, origin: origin) }
        return EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: "catPawOpen|" + site.api, video: "")
    }

    public func rule(for site: Site, origin: URL) -> SourceLineRule? {
        rules.isEmpty ? nil : rules[Self.key(site, origin: origin)]
    }

    /// Nil: the source follows the app's settings again.
    public func set(_ rule: SourceLineRule?, for site: Site, origin: URL) {
        let key = Self.key(site, origin: origin)
        guard rules[key] != rule else { return }
        rules[key] = rule
        save()
        onChange?()
    }

    /// Rules saved under a subscription's old address, moved to its new one.
    public func moveOrigin(from old: URL, to new: URL) {
        let keys = Array(rules.keys), moved = EpisodeSkipSettings.rescope(keys, from: old, to: new)
        guard moved != keys else { return }
        rules = Dictionary(zip(moved, keys.map { rules[$0]! }), uniquingKeysWith: { first, _ in first })
        save()
        onChange?()
    }

    public var syncValues: [String: SourceLineRule] { rules }
    public func adopt(_ items: [CloudSyncItem<SourceLineRule>]) {
        let next = Dictionary(items.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
        guard next != rules else { return }
        rules = next
        save()
    }

    private func save() {
        if rules.isEmpty { defaults.removeObject(forKey: Self.storageKey) }
        else if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: Self.storageKey) }
    }
}
