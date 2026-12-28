import Foundation
import Observation

/// Subscription-qualified hides. The same key scheme as `PinnedSources`.
@MainActor @Observable public final class HiddenSources {
    /// In the order they were hidden, as saved and synced.
    private var keys: [String] { didSet { lookup = Set(keys); sourceKeys = Set(keys.compactMap(Self.sourceComponent)) } }
    /// The same keys for `contains`, which runs for every source when the app starts and lists or searches its
    /// sources. Searching the list instead took seconds with thousands of sources hidden, long enough for iOS to
    /// kill the app as it started (report 39eb8ea19c38).
    private var lookup: Set<String>
    /// The `source` each saved key hides, for a history entry whose own key differs from the hide's
    /// (a Cloud Files folder, below). Rebuilt with `lookup`, so it costs nothing per entry.
    private var sourceKeys: Set<String>
    /// Bumps when a source is hidden or shown, so a cached source row can be reused until then.
    public private(set) var revision = 0
    private let defaults: UserDefaults
    /// Called after the list changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    private static let storageKey = "hiddenSources.v1"
    private static let builtInRestoreKey = "hiddenSources.builtInRestore.v1"
    private static let autoRestoreKey = "hiddenSources.autoRestore.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.packedList(forKey: Self.storageKey) ?? []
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

    /// The `source` a saved scope key hides: a scope is `[origin, source, video]` as JSON.
    private static func sourceComponent(of scope: String) -> String? {
        guard let data = scope.data(using: .utf8),
              let parts = try? JSONDecoder().decode([String].self, from: data), parts.count == 3 else { return nil }
        return parts[1]
    }

    public func contains(_ site: Site, origin: URL) -> Bool {
        !lookup.isEmpty && lookup.contains(key(site, origin: origin))
    }

    /// Whether there are `sites` and every one of them is hidden.
    public func containsAll(_ sites: [Site], origin: URL) -> Bool {
        !sites.isEmpty && sites.allSatisfy { contains($0, origin: origin) }
    }

    public func contains(_ context: PlaybackHistoryContext) -> Bool {
        guard !lookup.isEmpty else { return false }
        if lookup.contains(key(origin: context.origin, sourceKey: context.sourceKey)) { return true }
        // Cloud Files history keeps one sourceKey for every drive, while each drive hides under its own site key,
        // so the exact match above never fires for a watched folder: match the entry to its drive's hide instead
        // (#2360). A drive's key is unique to it, so no other subscription's source can match by mistake.
        return context.sourceKey == CloudFiles.sourceKey &&
            sourceKeys.contains(CloudFilesSource.keyPrefix + context.episodeFlag)
    }

    public func toggle(_ site: Site, origin: URL) {
        let key = key(site, origin: origin)
        if lookup.contains(key) { keys.removeAll { $0 == key } } else { keys.append(key) }
        defaults.set(packedList: keys, forKey: Self.storageKey)
        revision += 1
        onChange?()
    }

    public func insert(_ site: Site, origin: URL) {
        let key = key(site, origin: origin)
        guard !lookup.contains(key) else { return }
        keys.append(key)
        defaults.set(packedList: keys, forKey: Self.storageKey)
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
        defaults.set(packedList: keys, forKey: Self.storageKey)
        revision += 1
        onChange?()
    }

    /// Keys saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        let next = EpisodeSkipSettings.rescope(keys, from: old, to: new)
        guard next != keys else { return }
        keys = next
        defaults.set(packedList: keys, forKey: Self.storageKey)
        revision += 1
        onChange?()
    }

    /// The saved keys, in order, as iCloud sync compares them.
    public var savedKeys: [String] { keys }

    /// Merges `saved` into another profile's saved list (#5614): keys that profile already hid
    /// stay, duplicates are dropped, and nothing it hid on its own is unhidden. Returns how many
    /// keys were added.
    @discardableResult
    public static func mergeSavedKeys(_ saved: [String], into defaults: UserDefaults) -> Int {
        let existing = defaults.packedList(forKey: storageKey) ?? []
        var seen = Set(existing)
        let added = saved.filter { seen.insert($0).inserted }
        guard !added.isEmpty else { return 0 }
        defaults.set(packedList: existing + added, forKey: storageKey)
        // A profile not opened since these one-time repairs would show the copied sources again on its first open: the
        // viewer asked for them to be hidden.
        defaults.set(true, forKey: autoRestoreKey)
        defaults.set(true, forKey: builtInRestoreKey)
        return added.count
    }

    /// The list merged with other devices'.
    public func adopt(_ keys: [String]) {
        guard keys != self.keys else { return }
        self.keys = keys
        defaults.set(packedList: keys, forKey: Self.storageKey)
        revision += 1
    }

    /// Built-in sources used to be hidden automatically like any other, so once, every hidden
    /// built-in shows again. One the viewer hides afterwards stays hidden.
    public func restoreBuiltIns(_ sites: [Site], origin: URL) {
        guard !defaults.bool(forKey: Self.builtInRestoreKey), !sites.isEmpty else { return }
        let restored = Set(sites.filter(\.isBuiltIn).map { key($0, origin: origin) })
        if keys.contains(where: restored.contains) {
            keys.removeAll { restored.contains($0) }
            defaults.set(packedList: keys, forKey: Self.storageKey)
            revision += 1
            onChange?()
        }
        defaults.set(true, forKey: Self.builtInRestoreKey)
    }

    /// 1.7.13 hid a source automatically once it went red, in the same list as the viewer's own hides,
    /// and nothing brought it back. Failing sources are now only paused in search (`SourceHealth.paused`),
    /// so once, every hidden source that failed repeatedly shows again. One hidden while it worked was
    /// the viewer's choice and stays hidden. An empty list waits for the real subscription.
    public func restoreAutoHidden(_ sites: [Site], origin: URL, health: SourceHealth) {
        guard !defaults.bool(forKey: Self.autoRestoreKey), !sites.isEmpty else { return }
        let restored = Set(sites.filter { health.failedRepeatedly($0, origin: origin) }.map { key($0, origin: origin) })
        if keys.contains(where: restored.contains) {
            keys.removeAll { restored.contains($0) }
            defaults.set(packedList: keys, forKey: Self.storageKey)
            revision += 1
            onChange?()
        }
        defaults.set(true, forKey: Self.autoRestoreKey)
    }
}

extension Site {
    /// Identity "hide duplicate sources" compares: the actual api and ext,
    /// with relative addresses resolved against the subscription that
    /// offered the source. Two subscriptions can spell the same relative
    /// rule (`./js/rule.js`) for different files, and one subscription
    /// can run many rules through one shared engine api, so neither the
    /// raw api nor the raw ext alone tells a repeat from a neighbour
    /// (#6116). With no ext the api alone is the identity, and an empty
    /// api names nothing, so it is never a repeat. An ext that cannot
    /// be resolved or encoded is never a repeat either. A CatPawOpen bundle's
    /// sources all have the bundle as their api, and only their path in it tells
    /// them apart: without it, hiding repeats left one source of the whole
    /// bundle (#8628).
    public func duplicateKey(origin: URL) -> String? {
        let trimmedAPI = api.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAPI.isEmpty else { return nil }
        let resolvedAPI: String
        if trimmedAPI.hasPrefix("./") || trimmedAPI.hasPrefix("../") || trimmedAPI.hasPrefix("//") {
            // An address that can't be resolved names no file to compare: never a repeat.
            guard let resolved = try? WebAddress.resolve(trimmedAPI, relativeTo: origin) else { return nil }
            resolvedAPI = resolved.absoluteString
        } else {
            resolvedAPI = trimmedAPI
        }
        let source = resolvedAPI + (raw["catPawOpen"]?.string.map { "\n" + $0 } ?? "")
        let resolvedExt: JSONValue?
        do {
            // A built-in's own ext, not the one it runs with: that one adds the app's language and reads the
            // signed-in account's cookie from the Keychain, which this check (run as the Edit menu draws) needs neither of.
            resolvedExt = isBuiltIn ? raw["ext"] : try pluginExtension(origin: origin)
        } catch {
            return nil
        }
        guard let ext = resolvedExt, !ext.isBlank else { return source }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(ext), let text = String(data: data, encoding: .utf8) else { return nil }
        return source + "\n" + text
    }
}

extension JSONValue {
    fileprivate var isBlank: Bool {
        switch self {
        case .string(let value): value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .object(let value): value.isEmpty
        case .array(let value): value.isEmpty
        case .null: true
        case .number(_), .bool(_): false
        }
    }
}
