import Foundation
import Observation

/// A group the viewer made on the Sources page (#3670), for sources added one at a time (a single .py or .js file,
/// a one-source subscription) that otherwise each became a group of their own. A source moved into one leaves its
/// subscription's group, as a pinned source does; nothing else about it changes. A group works as the viewer's own tag:
/// it can be made by name before it has any source, chosen when adding a source, and it stays until it is deleted.
public struct SourceFolder: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Groups the viewer has not arranged are listed in the order they were made, on every device.
    public var created: Date
    /// Its sources, in the order they were moved in. Keys are subscription-qualified like `PinnedSources`.
    public var keys: [String]
    /// Where the viewer put it among the groups (#7545); lower comes first. Nil until the viewer first moves a group,
    /// and for a group made since, which then follows the arranged ones. Optional, so groups saved before it decode
    /// unchanged and a group never moved saves the same JSON as before.
    public var position: Double?

    public init(id: String = UUID().uuidString, name: String, created: Date = Date(), keys: [String] = [], position: Double? = nil) {
        self.id = id; self.name = name; self.created = created; self.keys = keys; self.position = position
    }
}

/// The viewer's source groups, saved with the library and synced like the source order.
@MainActor @Observable public final class SourceFolders {
    public private(set) var folders: [SourceFolder]
    /// Bumps on every change, so a cached source list can be reused until then.
    public private(set) var revision = 0
    /// Called after a change here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    private let defaults: UserDefaults
    static let storageKey = "sourceFolders.v1"
    /// The longest name kept; a group's name is a chip and a card title.
    public static let maxNameLength = 40

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        folders = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([SourceFolder].self, from: $0) } ?? []
    }

    public var isEmpty: Bool { folders.isEmpty }

    public nonisolated static func key(_ site: Site, origin: URL) -> String {
        EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: "")
    }

    /// The browsable, non-built-in sources in a subscription document, tagged with its origin so moving a whole
    /// subscription into a group files them under the same keys as Add Sources (#11123).
    public nonisolated static func groupableSites(in document: Subscription) -> [Site] {
        document.sites.compactMap { site in
            guard !site.isBuiltIn, !site.hidden, site.canBrowse(jarURL: document.spiderURL) else { return nil }
            var site = site
            site.provenance = SourceProvenance(origin: document.origin, spider: document.spiderURL)
            return site
        }
    }

    /// Resolve the saved keys against the same sources Add Sources can see, including the viewer's hidden
    /// sources and saved copies of switched-off subscriptions. Leave unresolved keys alone in storage: a
    /// subscription may still be loading, or another device may have synced its groups first.
    public nonisolated static func memberKeys(in folders: [SourceFolder], merged: Subscription?,
                                              entries: [SubscriptionEntry], documents: [String: Subscription]) -> [String: Set<String>] {
        var owner: [String: String] = [:]
        var members: [String: Set<String>] = [:]
        for folder in folders {
            members[folder.id] = []
            for key in folder.keys where owner[key] == nil { owner[key] = folder.id }
        }
        func collect(_ document: Subscription) {
            let spider = document.spiderURL
            for site in document.sites where !site.hidden {
                let key = Self.key(site, origin: document.origin)
                guard let id = owner[key], site.canBrowse(jarURL: spider) else { continue }
                members[id, default: []].insert(key)
                owner[key] = nil
                if owner.isEmpty { break }
            }
        }
        guard !owner.isEmpty else { return members }
        if let merged { collect(merged) }
        for entry in entries where !entry.enabled {
            if owner.isEmpty { break }
            if let document = documents[entry.address] { collect(document) }
        }
        return members
    }

    public func folder(id: String) -> SourceFolder? { folders.first { $0.id == id } }

    /// The group a source is in; the first one, should two devices have filed it in different groups.
    public func folder(containing site: Site, origin: URL) -> SourceFolder? {
        guard !folders.isEmpty else { return nil }
        let key = Self.key(site, origin: origin)
        return folders.first { $0.keys.contains(key) }
    }

    /// A new group, with `sites` moved into it (none makes an empty group, kept until it is deleted). A blank name
    /// makes nothing.
    @discardableResult
    public func create(named name: String, with sites: [Site] = [], origin: URL, now: Date = Date()) -> String? {
        let name = Self.clean(name)
        guard !name.isEmpty else { return nil }
        var seen = Set<String>()
        let moved = sites.map { Self.key($0, origin: origin) }.filter { seen.insert($0).inserted }
        var next = folders.map { folder in
            var folder = folder
            folder.keys.removeAll { moved.contains($0) }
            return folder
        }
        let folder = SourceFolder(name: name, created: now, keys: moved)
        next.append(folder)
        commit(next)
        return folder.id
    }

    public func rename(_ id: String, to name: String) {
        let name = Self.clean(name)
        guard !name.isEmpty, let index = folders.firstIndex(where: { $0.id == id }), folders[index].name != name else { return }
        var next = folders
        next[index].name = name
        commit(next)
    }

    /// Removes the group; its sources go back to their subscriptions' groups.
    public func delete(_ id: String) {
        let next = folders.filter { $0.id != id }
        guard next.count != folders.count else { return }
        commit(next)
    }

    /// Moves a source into the group `id`, at its end, or out of every group for nil. A group left with no sources
    /// stays: the viewer made it by name, as a tag to file sources under, and only Delete removes it.
    public func move(_ site: Site, origin: URL, to id: String?) {
        move([site], origin: origin, to: id)
    }

    /// Several sources at once, in the order given, with one save and one sync.
    public func move(_ sites: [Site], origin: URL, to id: String?) {
        guard !sites.isEmpty, id == nil || folders.contains(where: { $0.id == id }) else { return }
        var seen = Set<String>()
        let keys = sites.map { Self.key($0, origin: origin) }.filter { seen.insert($0).inserted }
        let moved = Set(keys)
        let next = folders.map { folder in
            var folder = folder
            if folder.id == id {
                let existing = Set(folder.keys)
                folder.keys.append(contentsOf: keys.filter { !existing.contains($0) })
            } else {
                folder.keys.removeAll { moved.contains($0) }
            }
            return folder
        }
        guard next != folders else { return }
        commit(next)
    }

    /// Keys saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        let next = folders.map { folder in
            var folder = folder
            folder.keys = EpisodeSkipSettings.rescope(folder.keys, from: old, to: new)
            return folder
        }
        guard next != folders else { return }
        commit(next)
    }

    /// The groups by id, as iCloud sync compares them.
    public var syncValues: [String: SourceFolder] {
        Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Moves the group `id` along the list by `offset` (#7545): -1 is one earlier, 1 one later, `-Int.max` to the top and
    /// `Int.max` to the bottom. Once every group has a place, only the moved group's changes, so two devices moving
    /// different groups at once both keep their move when iCloud merges each group's newest change; a group made
    /// since, or a gap too narrow to split, gives every group a place again, in the order shown.
    public func move(_ id: String, by offset: Int) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let count = folders.count
        let target = min(max(index + min(max(offset, -count), count), 0), count - 1)
        guard target != index else { return }
        var next = folders
        var moved = next.remove(at: index)
        moved.position = Self.position(at: target, among: next)
        next.insert(moved, at: target)
        if moved.position == nil {
            for place in next.indices { next[place].position = Double(place) }
        }
        commit(Self.arranged(next))
    }

    /// A place between the groups either side of `index` in `others`, or nil when one of them has none yet or the two
    /// are too close to split.
    nonisolated static func position(at index: Int, among others: [SourceFolder]) -> Double? {
        guard others.allSatisfy({ $0.position != nil }) else { return nil }
        let before = index > 0 ? others[index - 1].position : nil
        let after = index < others.count ? others[index].position : nil
        switch (before, after) {
        case let (low?, high?):
            let middle = low + (high - low) / 2
            return middle > low && middle < high ? middle : nil
        case let (low?, nil): return low + 1
        case let (nil, high?): return high - 1
        case (nil, nil): return nil
        }
    }

    /// The order groups are listed in: the ones the viewer placed, by place, then the rest in the order they were
    /// made. Two groups at one place, as two devices' moves can leave them, keep the order they were made in.
    public nonisolated static func arranged(_ folders: [SourceFolder]) -> [SourceFolder] {
        folders.sorted { first, second in
            switch (first.position, second.position) {
            case let (one?, two?) where one != two: one < two
            case (_?, nil): true
            case (nil, _?): false
            default: (first.created, first.id) < (second.created, second.id)
            }
        }
    }

    /// The groups merged with other devices', in the viewer's order (`arranged`).
    public func adopt(_ folders: [SourceFolder]) {
        let next = Self.arranged(folders)
        guard next != self.folders else { return }
        self.folders = next
        save()
        revision += 1
    }

    /// `local` with a backup's groups added (#3670): a group on both, by id or else by name, gains the backup's sources
    /// after its own and keeps this device's name; any other backup group is added, even one with no sources (a group
    /// is the viewer's own tag and stays until deleted). A source already in a group here stays there. Groups here keep
    /// their places; added ones follow them in the order they were made, unless this device has no groups yet, when the
    /// backup's own order is kept (#7545).
    public nonisolated static func merged(_ local: [SourceFolder], _ backup: [SourceFolder]) -> [SourceFolder] {
        var next = arranged(local)
        var last = next.compactMap(\.position).last ?? -1
        for index in next.indices where next[index].position == nil {
            last += 1
            next[index].position = last
        }
        var filed = Set(local.flatMap(\.keys))
        for group in backup {
            let keys = group.keys.filter { filed.insert($0).inserted }
            if let index = next.firstIndex(where: { $0.id == group.id }) ?? next.firstIndex(where: { $0.name == group.name }) {
                next[index].keys += keys
            } else {
                var added = group
                added.keys = keys
                if !local.isEmpty { added.position = nil }
                next.append(added)
            }
        }
        return arranged(next)
    }

    /// A name no group has yet: `base`, else `base 2`, `base 3`…
    public func unusedName(_ base: String) -> String {
        let names = Set(folders.map(\.name))
        guard names.contains(base) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !names.contains($0) }!
    }

    static func clean(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
    }

    private func commit(_ next: [SourceFolder]) {
        folders = next
        save()
        revision += 1
        onChange?()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(folders) { defaults.set(data, forKey: Self.storageKey) }
    }
}
