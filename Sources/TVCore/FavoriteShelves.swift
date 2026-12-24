import Foundation

/// A folder the viewer made on the Favorites page (#1540, #1884, #4496): their own group of favorites of any kind. It
/// works as a tag: a favorite can be in several, and leaving one keeps it a favorite. Folders are saved and synced apart
/// from the favorites list (`favoriteFolders`), which older builds read whole and so must never change shape.
public struct FavoriteFolder: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Folders are listed in the order they were made, on every device.
    public var created: Date
    /// Its favorites' keys (`FavoriteItem.key`), in the order they were added.
    public var keys: [String]

    public init(id: String = UUID().uuidString, name: String, created: Date = Date(), keys: [String] = []) {
        self.id = id; self.name = name; self.created = created; self.keys = keys
    }
}

/// How the Favorites page orders each kind (#7190, #4657). Pinned favorites come first in every order.
public enum FavoriteSort: String, CaseIterable, Sendable, Identifiable {
    /// Newest first: the list's own order.
    case added
    /// By title.
    case name
    /// The titles watched most recently first, then the rest newest first.
    case watched
    /// By source, so each source's favorites sit together under its name.
    case source
    /// By what kind of title it is: series, movies, anime… (`FavoriteType`).
    case type

    public var id: String { rawValue }
    /// Where the page keeps the choice.
    public static let key = "favorites.sort"
}

extension FavoriteItem {
    /// The name the Favorites page shows, sorts and searches by.
    public var title: String {
        switch self {
        case .live(let channel): channel.name
        case .video(let video): video.videoName
        case .episode(let episode): episode.video.videoName
        case .music(let track): track.title
        case .cloud(let file): file.fileName
        }
    }

    /// The source it was saved from, for sorting by source; empty when it has none to show.
    public var sourceName: String {
        switch self {
        case .live(let channel): channel.group
        case .video(let video): video.sourceName
        case .episode(let episode): episode.video.sourceName
        case .music(let track): track.artistLine
        case .cloud(let file): file.driveKey
        }
    }

    /// Other names a search finds it by: an episode's name, a song's artists.
    var searchNames: [String] {
        switch self {
        case .episode(let episode): [episode.video.videoName, episode.episodeName, episode.video.sourceName]
        case .video(let video): [video.videoName, video.sourceName]
        case .music(let track): [track.title, track.artistLine]
        default: [title]
        }
    }

    /// The title's place in Continue Watching (`PlaybackHistoryContext`), for the watched order; nil for live
    /// channels, songs and files.
    public var watchScope: String? {
        switch self {
        case .video(let video): EpisodeSkipSettings.scope(origin: video.origin, source: video.sourceKey, video: video.videoID)
        case .episode(let episode): EpisodeSkipSettings.scope(origin: episode.video.origin, source: episode.video.sourceKey, video: episode.video.videoID)
        default: nil
        }
    }
}

extension Favorites {
    /// The longest name kept; a folder's name is a chip.
    nonisolated public static let maxFolderNameLength = 40

    /// `items` in the page's order: the pinned ones first, in the order they were pinned (the latest on top), then the
    /// rest by `sort`. Ties keep the list's own order, newest first. `watched` is when each title was last played, by
    /// its `watchScope`.
    public nonisolated static func arranged(_ items: [FavoriteItem], sort: FavoriteSort, pins: [String] = [],
                                            watched: [String: Date] = [:]) -> [FavoriteItem] {
        let pinRank = Dictionary(pins.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let pinned = items.filter { pinRank[$0.key] != nil }.sorted { pinRank[$0.key]! < pinRank[$1.key]! }
        let rest = Array(items.enumerated().filter { pinRank[$0.element.key] == nil })
        let ordered: [(offset: Int, element: FavoriteItem)]
        switch sort {
        // By type, the page splits the list into its groups (`FavoriteTypeGroup`), each newest first.
        case .added, .type:
            ordered = rest
        case .name:
            ordered = rest.sorted { lhs, rhs in
                let order = lhs.element.title.localizedStandardCompare(rhs.element.title)
                return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
            }
        case .watched:
            ordered = rest.sorted { lhs, rhs in
                let left = lhs.element.watchScope.flatMap { watched[$0] }, right = rhs.element.watchScope.flatMap { watched[$0] }
                switch (left, right) {
                case let (left?, right?) where left != right: return left > right
                case (.some, nil): return true
                case (nil, .some): return false
                default: return lhs.offset < rhs.offset
                }
            }
        case .source:
            ordered = rest.sorted { lhs, rhs in
                let order = lhs.element.sourceName.localizedStandardCompare(rhs.element.sourceName)
                return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
            }
        }
        return pinned + ordered.map(\.element)
    }

    /// The favorites a search on the page finds (#7271): by title, an episode's or source's name, or a song's artists,
    /// as typed or by pinyin and initials, like the Sources page's search.
    public nonisolated static func matching(_ items: [FavoriteItem], _ typed: String) -> [FavoriteItem] {
        let query = SourceNameMatch.Query(typed)
        guard !query.isEmpty else { return items }
        let names = items.map(\.searchNames)
        SourceNameMatch.warm(names.joined())
        return zip(items, names).filter { _, names in names.contains { SourceNameMatch.matches(query, $0) } }.map(\.0)
    }

    // MARK: Pins (#7190)

    public func isPinned(_ item: FavoriteItem) -> Bool { pins.contains(item.key) }

    /// Puts a favorite at the top of its kind, above the ones pinned before it.
    public func pin(_ item: FavoriteItem) {
        guard contains(item) else { return }
        let next = [item.key] + pins.filter { $0 != item.key }
        guard next != pins else { return }
        commitPins(next)
    }

    public func unpin(_ item: FavoriteItem) {
        guard pins.contains(item.key) else { return }
        commitPins(pins.filter { $0 != item.key })
    }

    /// The pins as iCloud sync compares them: each one's place.
    public var pinSyncValues: [String: Int] { CloudSync.ranks(pins) }

    /// The pins merged with other devices', in their order.
    public func adoptPins(_ keys: [String]) {
        guard keys != pins else { return }
        pins = keys
        savePins()
    }

    // MARK: Folders (#1540, #1884)

    public func folder(id: String) -> FavoriteFolder? { folders.first { $0.id == id } }

    public func isInFolder(_ item: FavoriteItem, _ id: String) -> Bool {
        folder(id: id)?.keys.contains(item.key) == true
    }

    /// A new folder, with `items` in it (none makes an empty one, kept until it is deleted). A blank name makes nothing.
    @discardableResult
    public func createFolder(named name: String, with items: [FavoriteItem] = [], now: Date = Date()) -> String? {
        let name = Self.cleanFolderName(name)
        guard !name.isEmpty else { return nil }
        var seen = Set<String>()
        let folder = FavoriteFolder(name: name, created: now, keys: items.map(\.key).filter { seen.insert($0).inserted })
        commitFolders(folders + [folder])
        return folder.id
    }

    public func renameFolder(_ id: String, to name: String) {
        let name = Self.cleanFolderName(name)
        guard !name.isEmpty, let index = folders.firstIndex(where: { $0.id == id }), folders[index].name != name else { return }
        var next = folders
        next[index].name = name
        commitFolders(next)
    }

    /// Removes the folder. Its favorites stay favorites.
    public func deleteFolder(_ id: String) {
        let next = folders.filter { $0.id != id }
        guard next.count != folders.count else { return }
        if homeFolderID == id { setHomeFolder(nil) }
        commitFolders(next)
    }

    /// Adds a favorite to the folder `id`, at its end, or takes it out.
    public func setItem(_ item: FavoriteItem, inFolder id: String, _ included: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var next = folders
        if included {
            guard !next[index].keys.contains(item.key) else { return }
            next[index].keys.append(item.key)
        } else {
            guard next[index].keys.contains(item.key) else { return }
            next[index].keys.removeAll { $0 == item.key }
        }
        commitFolders(next)
    }

    /// Adds several favorites to the folder `id` at once (#8885), after the ones already in it.
    public func add(_ items: [FavoriteItem], toFolder id: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var seen = Set(folders[index].keys)
        let added = items.map(\.key).filter { seen.insert($0).inserted }
        guard !added.isEmpty else { return }
        var next = folders
        next[index].keys += added
        commitFolders(next)
    }

    /// Takes several favorites out of the folder `id` at once. They stay favorites.
    public func take(_ items: [FavoriteItem], outOfFolder id: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let gone = Set(items.map(\.key))
        guard folders[index].keys.contains(where: gone.contains) else { return }
        var next = folders
        next[index].keys.removeAll(where: gone.contains)
        commitFolders(next)
    }

    /// The folder Watch Now's Favorites row shows, while it exists.
    public var homeFolder: FavoriteFolder? { homeFolderID.flatMap { folder(id: $0) } }

    /// Has Watch Now's Favorites row show the folder `id`, or every favorite (nil).
    public func setHomeFolder(_ id: String?) {
        guard homeFolderID != id else { return }
        homeFolderID = id
        saveHomeFolder()
    }

    /// What of `items` Watch Now's Favorites row shows: the chosen folder's, or all of them when that would be nothing.
    public nonisolated static func home(_ items: [FavoriteItem], folder: FavoriteFolder?) -> [FavoriteItem] {
        guard let keys = folder.map({ Set($0.keys) }) else { return items }
        let kept = items.filter { keys.contains($0.key) }
        return kept.isEmpty ? items : kept
    }

    /// A name no folder has yet: `base`, else `base 2`, `base 3`…
    public func unusedFolderName(_ base: String) -> String {
        let names = Set(folders.map(\.name))
        guard names.contains(base) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !names.contains($0) }!
    }

    /// The folders by id, as iCloud sync compares them.
    public var folderSyncValues: [String: FavoriteFolder] {
        Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The folders merged with other devices', in the order they were made.
    public func adoptFolders(_ synced: [FavoriteFolder]) {
        let next = synced.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
        guard next != folders else { return }
        folders = next
        saveFolders()
    }

    /// `local` with a backup's folders added: a folder on both, by id or else by name, gains the backup's favorites after
    /// its own and keeps this device's name; any other backup folder is added, even an empty one.
    public nonisolated static func mergedFolders(_ local: [FavoriteFolder], _ backup: [FavoriteFolder]) -> [FavoriteFolder] {
        var next = local
        for folder in backup {
            if let index = next.firstIndex(where: { $0.id == folder.id }) ?? next.firstIndex(where: { $0.name == folder.name }) {
                var known = Set(next[index].keys)
                next[index].keys += folder.keys.filter { known.insert($0).inserted }
            } else {
                next.append(folder)
            }
        }
        return next.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    /// A backup's folders and pins: Replace takes the backup's, Merge adds them to this device's. An older backup has
    /// neither and leaves this device's alone, even on Replace.
    public func restoreShelves(folders backupFolders: [FavoriteFolder]?, pins backupPins: [String]?, replace: Bool) {
        if let backupFolders {
            let next = replace ? backupFolders.sorted { ($0.created, $0.id) < ($1.created, $1.id) } : Self.mergedFolders(folders, backupFolders)
            if next != folders { commitFolders(next) }
        }
        if let backupPins {
            var seen = Set<String>()
            let next = (replace ? backupPins : pins + backupPins).filter { seen.insert($0).inserted }
            if next != pins { commitPins(next) }
        }
    }

    nonisolated static func cleanFolderName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxFolderNameLength))
    }

    /// Pins and folder places of favorites whose keys changed (a subscription's new address, #982).
    func rekeyShelves(_ moved: [String: String]) {
        guard !moved.isEmpty else { return }
        func rekey(_ keys: [String]) -> [String] {
            var seen = Set<String>()
            return keys.map { moved[$0] ?? $0 }.filter { seen.insert($0).inserted }
        }
        let nextPins = rekey(pins)
        if nextPins != pins { commitPins(nextPins) }
        let nextFolders = folders.map { folder in var folder = folder; folder.keys = rekey(folder.keys); return folder }
        if nextFolders != folders { commitFolders(nextFolders) }
    }

    /// An unliked favorite leaves its pin and its folders, so liking it again later starts afresh.
    func forgetShelves(_ gone: Set<String>) {
        if pins.contains(where: gone.contains) { commitPins(pins.filter { !gone.contains($0) }) }
        guard folders.contains(where: { $0.keys.contains(where: gone.contains) }) else { return }
        commitFolders(folders.map { folder in var folder = folder; folder.keys.removeAll(where: gone.contains); return folder })
    }

    private func commitPins(_ next: [String]) {
        pins = next
        savePins()
        onPinsChange?()
    }

    private func commitFolders(_ next: [FavoriteFolder]) {
        folders = next
        saveFolders()
        onFoldersChange?()
    }
}

/// One source's favorites, for the page's By Source order (#4657).
public struct FavoriteSourceGroup: Identifiable, Sendable {
    public var name: String
    public var items: [FavoriteItem]
    public var id: String { name }

    /// `items` split by source, in the order each source first appears.
    public static func make(_ items: [FavoriteItem]) -> [FavoriteSourceGroup] {
        var groups: [FavoriteSourceGroup] = []
        var index: [String: Int] = [:]
        for item in items {
            if let at = index[item.sourceName] { groups[at].items.append(item); continue }
            index[item.sourceName] = groups.count
            groups.append(FavoriteSourceGroup(name: item.sourceName, items: [item]))
        }
        return groups
    }
}
