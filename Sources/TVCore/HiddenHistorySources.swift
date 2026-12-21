import Foundation
import Observation

/// Sources whose titles stay out of Playback History and Continue Watching while they still stay in Watch Now, search
/// and the Sources page (#4497, with #4915, #2538 and #8288). Hiding a source altogether (`HiddenSources`) also takes
/// its history away, but it takes the source off the Sources page too; this list is only about the history, so a
/// source can be browsed as usual while what is watched on it is not remembered on the home screen or in the history
/// page. The same subscription-qualified key scheme as `HiddenSources` (a scope is `[origin, source, video]`).
@MainActor @Observable public final class HiddenHistorySources {
    /// In the order they were hidden, as saved and synced.
    private var keys: [String] { didSet { lookup = Set(keys); sourceKeys = Set(keys.compactMap(Self.sourceComponent)) } }
    private var lookup: Set<String>
    /// The `source` each saved key hides, for a Cloud Files drive whose history entry keeps one sourceKey for every drive
    /// while its source key names the drive (the same match `HiddenSources` makes, #2360).
    private var sourceKeys: Set<String>
    /// Bumps when a source is hidden from the history or shown again, so `Store.visibleHistory` can be kept until then.
    public private(set) var revision = 0
    private let defaults: UserDefaults
    /// Called after the list changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    private static let storageKey = "hiddenHistorySources.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: Self.storageKey) ?? []
        keys = saved
        lookup = Set(saved)
        sourceKeys = Set(saved.compactMap(Self.sourceComponent))
    }

    public var isEmpty: Bool { lookup.isEmpty }

    private func key(origin: URL, sourceKey: String) -> String {
        EpisodeSkipSettings.scope(origin: origin, source: sourceKey, video: "")
    }

    private func key(_ site: Site, origin: URL) -> String {
        key(origin: site.origin(or: origin), sourceKey: site.sourceKey)
    }

    /// The key for a history entry's source. A Cloud Files folder's entry has one sourceKey for every drive, so its
    /// drive's source key (`builtin.files.<drive>`) is what the hide is saved under; a source page hides the same drive
    /// under that source key with the subscription's origin, and `contains` matches it by the source component.
    private func key(_ context: PlaybackHistoryContext) -> String {
        if context.sourceKey == CloudFiles.sourceKey {
            return key(origin: context.origin, sourceKey: CloudFilesSource.keyPrefix + context.episodeFlag)
        }
        return key(origin: context.origin, sourceKey: context.sourceKey)
    }

    /// The `source` a saved scope key hides: a scope is `[origin, source, video]` as JSON.
    private static func sourceComponent(of scope: String) -> String? {
        guard let data = scope.data(using: .utf8),
              let parts = try? JSONDecoder().decode([String].self, from: data), parts.count == 3 else { return nil }
        return parts[1]
    }

    public func contains(_ site: Site, origin: URL) -> Bool {
        guard !lookup.isEmpty else { return false }
        if lookup.contains(key(site, origin: origin)) { return true }
        // A Cloud Files drive hidden from the history page is saved under the entry's own origin; its source page
        // names the same drive by its source key alone.
        return site.isCloudFiles && sourceKeys.contains(site.key)
    }

    public func contains(_ context: PlaybackHistoryContext) -> Bool {
        guard !lookup.isEmpty else { return false }
        if lookup.contains(key(origin: context.origin, sourceKey: context.sourceKey)) { return true }
        return context.sourceKey == CloudFiles.sourceKey &&
            sourceKeys.contains(CloudFilesSource.keyPrefix + context.episodeFlag)
    }

    public func toggle(_ site: Site, origin: URL) {
        if site.isCloudFiles {
            toggle(sourceComponent: site.key, adding: key(site, origin: origin))
            return
        }
        toggleKey(key(site, origin: origin))
    }

    /// Hides or shows the source a history entry belongs to, as picked from the history page.
    public func toggle(_ context: PlaybackHistoryContext) {
        if context.sourceKey == CloudFiles.sourceKey {
            let source = CloudFilesSource.keyPrefix + context.episodeFlag
            toggle(sourceComponent: source, adding: key(origin: context.origin, sourceKey: source))
            return
        }
        toggleKey(key(context))
    }

    private func toggleKey(_ key: String) {
        if lookup.contains(key) { keys.removeAll { $0 == key } } else { keys.append(key) }
        saveChange()
    }

    /// Hides a source unless any of its saved keys hides it, then shows it by removing every one of those keys (a
    /// Cloud Files drive can be saved under the subscription's origin or under its entry's own origin).
    private func toggle(sourceComponent: String, adding key: String) {
        if sourceKeys.contains(sourceComponent) {
            keys.removeAll { Self.sourceComponent(of: $0) == sourceComponent }
        } else {
            keys.append(key)
        }
        saveChange()
    }

    private func saveChange() {
        defaults.set(keys, forKey: Self.storageKey)
        revision += 1
        onChange?()
    }

    public func insert(_ site: Site, origin: URL) {
        let key = key(site, origin: origin)
        guard !lookup.contains(key) else { return }
        keys.append(key)
        defaults.set(keys, forKey: Self.storageKey)
        revision += 1
        onChange?()
    }

    /// Hides or shows many sources in one change: one save, one revision, one sync.
    public func setHidden(_ sites: [Site], origin: URL, hidden: Bool) {
        let changed = Set(sites.map { key($0, origin: origin) })
        var next = keys
        if hidden {
            var present = lookup
            for site in sites {
                let key = key(site, origin: origin)
                if present.insert(key).inserted { next.append(key) }
            }
        } else {
            next.removeAll { changed.contains($0) }
        }
        guard next != keys else { return }
        keys = next
        defaults.set(keys, forKey: Self.storageKey)
        revision += 1
        onChange?()
    }

    /// Keys saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        let next = EpisodeSkipSettings.rescope(keys, from: old, to: new)
        guard next != keys else { return }
        keys = next
        defaults.set(keys, forKey: Self.storageKey)
        revision += 1
        onChange?()
    }

    /// The saved keys, in order, as iCloud sync compares them.
    public var savedKeys: [String] { keys }

    /// The list merged with other devices'.
    public func adopt(_ keys: [String]) {
        guard keys != self.keys else { return }
        self.keys = keys
        defaults.set(keys, forKey: Self.storageKey)
        revision += 1
    }
}
