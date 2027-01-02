import Foundation

public enum SourceLists {
    /// Row keys can include signed subscription addresses.
    public static func accessibilityID(_ key: String) -> String { PluginChecksum.sha256(Data(key.utf8)) }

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
    public init(kind: Kind, title: String, sites: [Site]) {
        self.kind = kind; self.title = title; self.sites = sites
    }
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
    /// `folders` are the viewer's own groups (#3670), and `folderKey` a source's key in them. A group is like a playlist:
    /// a source in one shows there too, and stays where it was as well (Recommended, Drives & Servers, Telegram, its
    /// subscription's group or Pinned). Owner, 12-20: a source vanishing from its subscription once grouped read as lost.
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
        let pinnedSites = pinOrder.filter { eligible($0) }
        if !pinnedSites.isEmpty { groups.append(SourceGroup(kind: .pinned, title: "Pinned Group", sites: pinnedSites)) }
        let telegramSites = builtIns.filter { $0.isTelegram && eligible($0) && !isPinned($0, fallback: builtInOrigin) }
        // Drives and media servers stay built-in sources (searched, run in-process), but they are the viewer's own, not
        // sources included with Yingxia: they get their own group right after Recommended.
        let builtInSites = builtIns.filter { !$0.isTelegram && !$0.isCloudFiles && eligible($0) && !isPinned($0, fallback: builtInOrigin) }
        let cloudFilesSites = builtIns.filter { $0.isCloudFiles && eligible($0) && !isPinned($0, fallback: builtInOrigin) }
        if !builtInSites.isEmpty { groups.append(SourceGroup(kind: .builtIn, title: "Recommended", sites: builtInSites)) }
        if !cloudFilesSites.isEmpty { groups.append(SourceGroup(kind: .cloudFiles, title: "Drives & Servers", sites: cloudFilesSites)) }
        if !telegramSites.isEmpty { groups.append(SourceGroup(kind: .telegram, title: "Telegram", sites: telegramSites)) }
        if !filing.isEmpty {
            var seen = Set<String>()
            let candidates = (builtIns + mergedSites.filter { !$0.isBuiltIn } + pinOrder).filter { site in
                filed(site) && eligible(site) && seen.insert(site.id).inserted
            }
            for (index, folder) in folders.enumerated() {
                let own = candidates.filter { filing[folderKey($0)]?.folder == index }
                    .sorted { filing[folderKey($0)]!.rank < filing[folderKey($1)]!.rank }
                if !own.isEmpty { groups.append(SourceGroup(kind: .folder(folder.id), title: folder.name, sites: own)) }
            }
        }
        // Each subscription's sources, gathered in one pass: filtering every merged source again for each subscription took
        // seconds with hundreds of subscriptions (#7868).
        var byOrigin: [URL: [Site]] = [:]
        for site in mergedSites where !site.isBuiltIn {
            if let origin = site.provenance?.origin { byOrigin[origin, default: []].append(site) }
        }
        for entry in entries where entry.enabled {
            guard let origin = documents[entry.address]?.origin else { continue }
            // A pinned source stays in its subscription too, as a filed one does (#10613): pinning moved it out, which read as lost.
            let own = (byOrigin[origin] ?? []).filter { eligible($0) }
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

    /// Hide Grouped Sources on All Sources (#11564): while organizing, a source already filed into one of
    /// the viewer's groups leaves its original group (its subscription's, Pinned, Recommended…), so what
    /// stays listed there is what is still ungrouped. The viewer's groups keep their sources, and Hidden
    /// Sources stays whole for managing them. An original group emptied this way drops off the page.
    /// Off by default at the call site: a grouped source otherwise stays in its subscription too, since
    /// vanishing from it once grouped read as lost.
    public static func hidingGrouped(_ groups: [SourceGroup], groupedKeys: Set<String>, key: (Site) -> String) -> [SourceGroup] {
        guard !groupedKeys.isEmpty else { return groups }
        return groups.compactMap { group in
            guard group.folderID == nil, group.kind != .hidden else { return group }
            var group = group
            group.sites = group.sites.filter { !groupedKeys.contains(key($0)) }
            return group.sites.isEmpty ? nil : group
        }
    }

    /// The Watch Now source row. Pinned and built-in sources keep the order they were given.
    /// Telegram channels follow the sources page's Telegram group, and every other source follows
    /// the sources page: one subscription after another, in that page's order.
    /// Hidden sources stay in their group on the sources page and do not join this row.
    /// `arrange` is the viewer's own order (Arrange Sources) while it is on: then it orders the whole row, pinned and
    /// built-in sources too, as it does the sources page and search (#4255). Sources it hasn't seen keep their places
    /// after the ones it has.
    public static func homeRow(pinned: [Site], builtIn: [Site], groups: [SourceGroup], arrange: (([Site]) -> [Site])? = nil) -> [Site] {
        // A source in one of the viewer's groups is in its own place too: the row takes it once, where it comes first.
        var placed = Set((pinned + builtIn).map(\.id))
        let directory = groups.filter { $0.kind != .hidden }.flatMap(\.sites)
        let row = pinned + builtIn + directory.filter { placed.insert($0.id).inserted }
        return arrange?(row) ?? row
    }
}

/// A subscription's card on the Sources page: which group it opens, and when it gives way to the viewer's own groups.
public enum SubscriptionFiling {
    /// Source count label for a subscription card (#10868): keeps the plain total unless some sources are hidden.
    public static func sourceCountText(visible: Int, total: Int) -> String {
        let clamped = min(max(visible, 0), max(total, 0))
        guard clamped < total else { return L10n.text("%lld sources", total) }
        return L10n.text("%lld / %lld sources", clamped, total)
    }

    /// The sources of enabled subscriptions that bring exactly one, keyed by their own subscription's address so two
    /// sources of the same name from different subscriptions stay apart.
    public static func singleSourceKeys(entries: [SubscriptionEntry], documents: [String: Subscription]) -> Set<String> {
        Set(entries.compactMap { entry in
            guard entry.enabled, let document = documents[entry.address], document.sites.count == 1,
                  let site = document.sites.first else { return nil }
            return SourceFolders.key(site, origin: document.origin)
        })
    }

    /// Whether the subscription brings the sources the app lists as Recommended. A Telegram channel's source and a drive's
    /// are built in too, but they go to the Telegram and Drives & Servers groups, so neither counts: a channel added as a
    /// subscription would otherwise take Recommended's card away and open it under its own name.
    public static func bringsBuiltIns(_ entry: SubscriptionEntry, document: Subscription?) -> Bool {
        entry.enabled && document?.sites.contains { $0.isBuiltIn && !$0.isTelegram && !$0.isCloudFiles } == true
    }

    /// A public Telegram channel added as a subscription (`https://t.me/<channel>`): its only source is the channel's.
    public static func isTelegramChannel(_ document: Subscription?) -> Bool {
        guard let document, !document.sites.isEmpty else { return false }
        return document.sites.allSatisfy(\.isTelegram)
    }

    /// The turned-on subscription a Telegram channel's source was added as. The source itself reads as built in
    /// (it joins the Telegram group, not a subscription's), so provenance cannot name its subscription the way it
    /// does other sources'; without this its menus offered no way to open that subscription and remove the channel
    /// from where it shows (#6652). A channel added twice under two addresses is the first one's, as elsewhere.
    public static func entry(for site: Site, entries: [SubscriptionEntry], documents: [String: Subscription]) -> SubscriptionEntry? {
        guard site.isTelegram else { return nil }
        return entries.first { $0.enabled && documents[$0.address]?.sites.contains { $0.key == site.key } == true }
    }

    /// The group a turned-on subscription's card opens, and the sources of its own there. Its own group; for a Telegram
    /// channel, the group its channel shows in (Telegram, Pinned, one of the viewer's or Hidden), as a channel's source
    /// joins no subscription's group; for the subscription that brings Yingxia's sources, Recommended. Nil when there is
    /// none: the card then opens the subscription's settings.
    public static func card(for entry: SubscriptionEntry, document: Subscription?, groups: [SourceGroup]) -> (opens: SourceGroup, sites: [Site])? {
        if entry.enabled, let own = groups.first(where: { $0.id == entry.address }) { return (own, own.sites) }
        guard entry.enabled, let document else { return nil }
        if isTelegramChannel(document) {
            let keys = Set(document.sites.map(\.key))
            guard let group = groups.first(where: { $0.sites.contains { keys.contains($0.key) } }) else { return nil }
            return (group, group.sites.filter { keys.contains($0.key) })
        }
        guard bringsBuiltIns(entry, document: document), let builtIn = groups.first(where: { $0.kind == .builtIn }) else { return nil }
        return (builtIn, builtIn.sites)
    }

    /// A subscription whose every source the viewer filed into their own groups: with Hide Grouped Subscriptions on, its
    /// card gives way to theirs (#3670, #9935). A filed source stays in its subscription's group too, so that group counts
    /// only by a source in it that was never filed. Hiding every source in a group empties the group, so a filed source
    /// waiting in Hidden stands its card down too, or the card came back (#6502). A source never filed, hidden or pinned,
    /// is in no group of the viewer's and keeps the card: without it there was no way to edit the subscription (#8104).
    public static func away(entry: SubscriptionEntry, groups: [SourceGroup], document: Subscription?, folders: [SourceFolder], folderKey: (Site) -> String) -> Bool {
        guard let document else { return false }
        return !awayAddresses(entries: [entry], groups: groups, documents: [entry.address: document], folders: folders, folderKey: folderKey).isEmpty
    }

    /// The addresses of the subscriptions `away` stands down, for all of them at once: asking `away` of each went through
    /// every group again for every subscription, which took seconds on the Sources page with hundreds of them (#7868).
    public static func awayAddresses(entries: [SubscriptionEntry], groups: [SourceGroup], documents: [String: Subscription],
                                     folders: [SourceFolder], folderKey: (Site) -> String) -> Set<String> {
        guard !folders.isEmpty else { return [] }
        let filed = Set(folders.flatMap(\.keys))
        // The subscriptions, by origin, with a filed source in one of the viewer's groups or in Hidden; and those with a
        // source that was never filed, hidden, pinned or in their own group, whose card stays (#8104).
        var origins = Set<URL>()
        var unfiled = Set<URL>()
        for group in groups {
            let gathers = group.folderID != nil || group.kind == .hidden
            for site in group.sites {
                guard let origin = site.provenance?.origin else { continue }
                if !filed.contains(folderKey(site)) { unfiled.insert(origin) }
                else if gathers { origins.insert(origin) }
            }
        }
        return Set(entries.compactMap { entry in
            guard entry.enabled, let document = documents[entry.address], !document.sites.contains(where: \.isBuiltIn),
                  origins.contains(document.origin), !unfiled.contains(document.origin) else { return nil }
            return entry.address
        })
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

    /// The displayed addresses after `address` goes to the front (or the back) of them, so a group far
    /// down a long list reaches an end in one tap instead of a step at a time (#5008, #6648).
    public static func moving(_ address: String, toFront: Bool, in displayed: [String]) -> [String] {
        guard let from = displayed.firstIndex(of: address) else { return displayed }
        var next = displayed
        next.remove(at: from)
        next.insert(address, at: toFront ? 0 : next.count)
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
