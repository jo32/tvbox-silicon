import Foundation

public enum SourceLists {
    /// Sources the home row, the home picker, and the More count may use.
    public static func browsable(_ sites: [Site], jarURL: URL?, userHidden: (Site) -> Bool) -> [Site] {
        SourceStrategy.arrange(sites) { !$0.hidden && $0.canBrowse(jarURL: jarURL) && !userHidden($0) }
    }
}

public struct SourceGroup: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case pinned, builtIn, subscription(String)
        /// The viewer's Telegram channels, on their own instead of mixed into Recommended:
        /// they are added one channel at a time, and read differently from every other source.
        case telegram
        /// The viewer's cloud drives and media servers from Cloud Files (Quark, Baidu, Emby, Jellyfin, Plex, fnOS, AList…),
        /// each a "My <drive>" source: theirs, not sources included with Yingxia, so not in Recommended (#3597), yet on
        /// the Sources page beside it to switch between quickly (#3188).
        case cloudFiles
        /// A group the viewer made (`SourceFolders`), by its id.
        case folder(String)
        /// The sources the viewer hid, last on the page.
        case hidden
    }
    /// The id a group made by the viewer has on the page.
    public static func folderID(_ id: String) -> String { "folder." + id }
    /// The viewer's group this is, by its `SourceFolder` id.
    public var folderID: String? { if case .folder(let id) = kind { id } else { nil } }
    public var kind: Kind
    public var title: String
    public var sites: [Site]
    public var id: String {
        switch kind {
        case .pinned: "pinned"
        case .builtIn: "builtIn"
        case .subscription(let address): address
        case .telegram: "telegram"
        case .cloudFiles: "cloudFiles"
        case .folder(let id): Self.folderID(id)
        case .hidden: "hidden"
        }
    }
}

public enum SourceGroups {
    /// `folders` are the viewer's own groups (#3670), and `folderKey` a source's key in them: a source in one leaves
    /// Recommended, Drives & Servers, Telegram or its subscription's group for it. A pinned source stays pinned.
    public static func make(entries: [SubscriptionEntry], documents: [String: Subscription], builtIns: [Site], builtInOrigin: URL, mergedSites: [Site], pinOrder: [Site], userHidden: (Site) -> Bool, includeHidden: Bool, jarURL: URL?,
                            folders: [SourceFolder] = [], folderKey: (Site) -> String = { _ in "" }) -> [SourceGroup] {
        func isPinned(_ site: Site, fallback: URL) -> Bool {
            let origin = site.origin(or: fallback)
            return pinOrder.contains { $0.sourceKey == site.sourceKey && $0.origin(or: fallback) == origin }
        }
        func eligible(_ site: Site) -> Bool {
            !site.hidden && site.canBrowse(jarURL: jarURL) && (includeHidden || !userHidden(site))
        }
        // Each filed source's group and place in it; the first group wins should two devices disagree.
        var filing: [String: (folder: Int, rank: Int)] = [:]
        for (index, folder) in folders.enumerated() {
            for (rank, key) in folder.keys.enumerated() where filing[key] == nil { filing[key] = (index, rank) }
        }
        func filed(_ site: Site) -> Bool { !filing.isEmpty && filing[folderKey(site)] != nil }
        var groups: [SourceGroup] = []
        let pinnedSites = pinOrder.filter(eligible)
        if !pinnedSites.isEmpty { groups.append(SourceGroup(kind: .pinned, title: "Pinned Group", sites: pinnedSites)) }
        let telegramSites = builtIns.filter { $0.isTelegram && eligible($0) && !isPinned($0, fallback: builtInOrigin) && !filed($0) }
        // Drives and media servers stay built-in sources (searched, run in-process), but they are the viewer's own, not
        // sources included with Yingxia: they get their own group right after Recommended.
        let builtInSites = builtIns.filter { !$0.isTelegram && !$0.isCloudFiles && eligible($0) && !isPinned($0, fallback: builtInOrigin) && !filed($0) }
        let cloudFilesSites = builtIns.filter { $0.isCloudFiles && eligible($0) && !isPinned($0, fallback: builtInOrigin) && !filed($0) }
        if !builtInSites.isEmpty { groups.append(SourceGroup(kind: .builtIn, title: "Recommended", sites: builtInSites)) }
        if !cloudFilesSites.isEmpty { groups.append(SourceGroup(kind: .cloudFiles, title: "Drives & Servers", sites: cloudFilesSites)) }
        if !telegramSites.isEmpty { groups.append(SourceGroup(kind: .telegram, title: "Telegram", sites: telegramSites)) }
        if !filing.isEmpty {
            var seen = Set<String>()
            let candidates = (builtIns + mergedSites.filter { !$0.isBuiltIn }).filter { site in
                filed(site) && eligible(site) && !isPinned(site, fallback: site.isBuiltIn ? builtInOrigin : site.origin(or: builtInOrigin))
                    && seen.insert(site.id).inserted
            }
            for (index, folder) in folders.enumerated() {
                let own = candidates.filter { filing[folderKey($0)]?.folder == index }
                    .sorted { filing[folderKey($0)]!.rank < filing[folderKey($1)]!.rank }
                if !own.isEmpty { groups.append(SourceGroup(kind: .folder(folder.id), title: folder.name, sites: own)) }
            }
        }
        for entry in entries where entry.enabled {
            guard let origin = documents[entry.address]?.origin else { continue }
            let own = mergedSites.filter { !$0.isBuiltIn && $0.provenance?.origin == origin && !isPinned($0, fallback: origin) && eligible($0) && !filed($0) }
            let arranged = SourceStrategy.arrange(own, where: { _ in true })
            if !arranged.isEmpty { groups.append(SourceGroup(kind: .subscription(entry.address), title: entry.title, sites: arranged)) }
        }
        // Hidden sources leave their groups and wait in one group at the end, where they can be unhidden.
        if !includeHidden {
            let hidden = (builtIns + mergedSites.filter { !$0.isBuiltIn }).filter { !$0.hidden && $0.canBrowse(jarURL: jarURL) && userHidden($0) }
            if !hidden.isEmpty { groups.append(SourceGroup(kind: .hidden, title: "Hidden Sources", sites: hidden)) }
        }
        return groups
    }

    /// The Watch Now source row. Pinned and built-in sources keep the order they were given.
    /// Telegram channels follow the sources page's Telegram group, and every other source follows
    /// the sources page: one subscription after another, in that page's order.
    /// Hidden sources stay in their group on the sources page and do not join this row.
    /// `arrange` is the viewer's own order (Arrange Sources) while it is on: then it orders the whole row, pinned and
    /// built-in sources too, as it does the sources page and search (#4255). Sources it hasn't seen keep their places
    /// after the ones it has.
    public static func homeRow(pinned: [Site], builtIn: [Site], groups: [SourceGroup], arrange: (([Site]) -> [Site])? = nil) -> [Site] {
        let placed = Set((pinned + builtIn).map(\.id))
        let directory = groups.filter { $0.kind != .hidden }.flatMap(\.sites)
        let row = pinned + builtIn + directory.filter { !placed.contains($0.id) }
        return arrange?(row) ?? row
    }
}

/// Whether a subscription's card can stand down because all its sources already appear in other groups.
public enum SubscriptionFiling {
    /// `document` is the subscription's loaded copy; `hasFolders` says whether the viewer made any group.
    public static func away(entry: SubscriptionEntry, groups: [SourceGroup], document: Subscription?, hasFolders: Bool) -> Bool {
        guard entry.enabled, !groups.contains(where: { $0.id == entry.address }), let document else { return false }
        // Telegram channels gather in their group, whose card stands for them. Their own card would otherwise fall
        // back to Recommended and open other subscriptions' sources under a "t.me" title.
        if !document.sites.isEmpty, document.sites.allSatisfy(\.isTelegram) {
            return groups.contains { group in group.sites.contains { document.sites.contains($0) } }
        }
        guard hasFolders, !document.sites.contains(where: \.isBuiltIn) else { return false }
        return groups.contains { group in group.folderID != nil && group.sites.contains { $0.provenance?.origin == document.origin } }
    }
}

public enum SubscriptionOrder {
    /// The displayed addresses after `address` is dropped onto the header of `target`. Dropping onto an
    /// earlier header inserts before it, onto a later header inserts after it. Indexes are from before the removal.
    public static func moving(_ address: String, onto target: String, in displayed: [String]) -> [String] {
        guard address != target, let from = displayed.firstIndex(of: address), let to = displayed.firstIndex(of: target) else { return displayed }
        var next = displayed
        next.remove(at: from)
        // After the removal a later target sits at `to - 1`, so inserting at `to` lands after it.
        next.insert(address, at: to)
        return next
    }

    public static func applying(displayed: [String], to subscriptions: [SubscriptionEntry]) -> [SubscriptionEntry] {
        let shown = Set(displayed)
        var next = displayed.makeIterator()
        return subscriptions.map { entry in
            guard shown.contains(entry.address), let address = next.next(), let replacement = subscriptions.first(where: { $0.address == address }) else { return entry }
            return replacement
        }
    }
}
