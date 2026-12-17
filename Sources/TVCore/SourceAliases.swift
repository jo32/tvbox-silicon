import Foundation
import Observation

/// A name and a note the viewer gives a source (#7202), to tell apart sources that share a name across subscriptions.
/// Either may be empty: a note alone keeps the subscription's name.
public struct SourceAlias: Codable, Equatable, Sendable {
    public var name: String
    public var note: String

    public init(name: String = "", note: String = "") {
        self.name = SourceAliases.clean(name, limit: SourceAliases.maxNameLength)
        self.note = SourceAliases.clean(note, limit: SourceAliases.maxNoteLength)
    }

    public var isEmpty: Bool { name.isEmpty && note.isEmpty }
}

/// The viewer's names and notes for sources, saved with the library and synced like the source groups. Keys are
/// subscription-qualified like `PinnedSources`, so a name follows its source and not another subscription's of the same
/// key. The merged subscription shows sources under these names (`Site.aliased`), so every place that names a source
/// says the viewer's name; the source's own page still shows the subscription's.
@MainActor @Observable public final class SourceAliases {
    public private(set) var aliases: [String: SourceAlias]
    /// Bumps on every change, so a cached source list can be reused until then.
    public private(set) var revision = 0
    /// Called after a change here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    /// Called after every change, `adopt` included, so the store shows sources under their new names.
    @ObservationIgnored public var onUpdate: (@MainActor () -> Void)?
    private let defaults: UserDefaults
    static let storageKey = "sourceAliases.v1"
    /// A name is a card title and a chip; a note is a line under it.
    public nonisolated static let maxNameLength = 40
    public nonisolated static let maxNoteLength = 120

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        aliases = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([String: SourceAlias].self, from: $0) } ?? [:]
    }

    public var isEmpty: Bool { aliases.isEmpty }

    public nonisolated static func key(_ site: Site, origin: URL) -> String { SourceFolders.key(site, origin: origin) }

    public func alias(for site: Site, origin: URL) -> SourceAlias? {
        guard !aliases.isEmpty else { return nil }
        return aliases[Self.key(site, origin: origin)]
    }

    /// Gives `site` a name and a note; both empty takes them away.
    public func set(_ site: Site, origin: URL, to alias: SourceAlias) {
        let key = Self.key(site, origin: origin)
        var next = aliases
        next[key] = alias.isEmpty ? nil : alias
        guard next != aliases else { return }
        commit(next)
    }

    /// `sites` under the viewer's names and notes; unchanged when there are none.
    public func applied(to sites: [Site], origin: URL) -> [Site] {
        guard !aliases.isEmpty else { return sites }
        return sites.map { site in alias(for: site, origin: origin).map(site.aliased) ?? site }
    }

    /// Keys saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        let keys = Array(aliases.keys)
        let moved = EpisodeSkipSettings.rescope(keys, from: old, to: new)
        guard moved != keys else { return }
        var next: [String: SourceAlias] = [:]
        for (key, value) in zip(moved, keys.map { aliases[$0]! }) { next[key] = value }
        commit(next)
    }

    /// The names by key, as iCloud sync compares them.
    public var syncValues: [String: SourceAlias] { aliases }

    /// The names merged with other devices'.
    public func adopt(_ aliases: [String: SourceAlias]) {
        guard aliases != self.aliases else { return }
        self.aliases = aliases
        save()
        revision += 1
        onUpdate?()
    }

    /// `local` with a backup's names added: a source named on both keeps this device's.
    public nonisolated static func merged(_ local: [String: SourceAlias], _ backup: [String: SourceAlias]) -> [String: SourceAlias] {
        local.merging(backup) { mine, _ in mine }
    }

    nonisolated static func clean(_ text: String, limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    private func commit(_ next: [String: SourceAlias]) {
        aliases = next
        save()
        revision += 1
        onChange?()
        onUpdate?()
    }

    private func save() {
        if aliases.isEmpty { defaults.removeObject(forKey: Self.storageKey) }
        else if let data = try? JSONEncoder().encode(aliases) { defaults.set(data, forKey: Self.storageKey) }
    }
}

extension Site {
    /// This source under the viewer's name and with their note (#7202). The subscription's name stays in `ownName`.
    public func aliased(_ alias: SourceAlias) -> Site {
        var copy = self
        if !alias.name.isEmpty, alias.name != name {
            copy.ownName = ownName ?? name
            copy.name = alias.name
        }
        copy.note = alias.note.isEmpty ? nil : alias.note
        return copy
    }

    /// The name its subscription gives it, whatever the viewer calls it.
    public var subscriptionName: String { ownName ?? name }
}

extension Subscription {
    /// The subscription with its sources under the viewer's names and notes (`SourceAliases`).
    @MainActor public func withAliases(_ aliases: SourceAliases) -> Subscription {
        guard !aliases.isEmpty else { return self }
        return Subscription(origin: origin, importedAt: importedAt, sites: aliases.applied(to: sites, origin: origin), lives: lives, raw: raw)
    }
}
