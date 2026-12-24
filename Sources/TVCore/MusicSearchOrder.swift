import Foundation

/// The order music sources are asked in, as the listener arranged it (owner 12-16: Sources › Music › Play Order, the
/// Audio Source sheet's Edit, Music Settings › Search Order). Kept per source, not per catalog, and every source on its
/// own: each music server (`server:<id>`, #8264), each subscription channel, each LX Music source (`lx:<id>`), each source
/// marked music (`spider:<id>`), in any order among the others. This is the one order: the LX Music library follows it (`LXSourceLibrary.arrange`), and its
/// own Move to Top writes into it (`followLX`). Nothing saved means the recommended order: the music servers, the
/// channels, the LX Music sources, then the sources marked music.
public enum MusicSearchOrder {
    /// Posted when the listener changes the order here; cloud adoption deliberately does not post it.
    public static let changed = Notification.Name("MusicSearchOrder.changed")
    /// No dot in the key: dotted keys don't redraw on iOS 17 (`StoredSetting`).
    static let key = "musicSearchOrder"

    public static func saved(_ defaults: UserDefaults = .standard) -> [MusicProviderID] {
        (defaults.stringArray(forKey: key) ?? []).map(MusicProviderID.init(rawValue:))
    }
    public static func isCustom(_ defaults: UserDefaults = .standard) -> Bool { !saved(defaults).isEmpty }
    public static func save(_ providers: [MusicProviderID], defaults: UserDefaults = .standard) {
        defaults.set(providers.map(\.rawValue), forKey: key)
        NotificationCenter.default.post(name: changed, object: defaults)
    }
    /// Back to the recommended order. The LX Music sources keep their own order.
    public static func reset(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        NotificationCenter.default.post(name: changed, object: defaults)
    }
    /// The order merged with other devices' (#8367). Empty is the recommended order, as after a reset there.
    public static func adopt(_ providers: [MusicProviderID], defaults: UserDefaults = .standard) {
        guard providers != saved(defaults) else { return }
        if providers.isEmpty { defaults.removeObject(forKey: key) }
        else { defaults.set(providers.map(\.rawValue), forKey: key) }
    }

    /// Each source once, where it first comes in `routes`.
    public static func providers(in routes: MusicRoutes) -> [MusicProviderID] {
        var seen: [MusicProviderID] = []
        for route in routes.order where !seen.contains(route.provider) { seen.append(route.provider) }
        return seen
    }

    /// The listener's order over the sources there are now. A source the listener never placed (a channel a
    /// subscription update added, an LX Music source imported later) keeps its recommended place: right after the source
    /// it follows there, so a new source of a kind goes after the others of its kind. An order saved before the sources
    /// were each placed named the LX Music sources and the sources marked music as one: each block opens in place.
    public static func merged(_ user: [MusicProviderID], recommended: [MusicProviderID]) -> [MusicProviderID] {
        let user = user.flatMap { provider -> [MusicProviderID] in
            if provider == .lx, !recommended.contains(.lx) { return recommended.filter { $0.lxSourceID != nil } }
            if provider == .spider, !recommended.contains(.spider) { return recommended.filter { $0.spiderID != nil } }
            return [provider]
        }
        var result: [MusicProviderID] = []
        for provider in user where recommended.contains(provider) && !result.contains(provider) { result.append(provider) }
        for (index, provider) in recommended.enumerated() where !result.contains(provider) {
            if let before = recommended[..<index].last(where: result.contains), let at = result.firstIndex(of: before) {
                result.insert(provider, at: at + 1)
            } else {
                result.insert(provider, at: 0)
            }
        }
        return result
    }

    /// The order after the rows at `offsets` move to `destination`, as `List.onMove` gives them.
    public static func moved(_ providers: [MusicProviderID], from offsets: IndexSet, to destination: Int) -> [MusicProviderID] {
        var list = providers
        let moving = offsets.filter(list.indices.contains).map { list[$0] }
        for index in offsets.sorted(by: >) where list.indices.contains(index) { list.remove(at: index) }
        let at = min(list.count, max(0, destination - offsets.filter { $0 < destination }.count))
        list.insert(contentsOf: moving, at: at)
        return list
    }

    /// The LX Music sources' own order within `providers`.
    public static func lxOrder(_ providers: [MusicProviderID]) -> [String] { providers.compactMap(\.lxSourceID) }

    /// The LX Music library's own order changed (Move to Top on a source's page): the saved order takes it, the LX
    /// sources trading the places they hold among the others.
    public static func followLX(_ ids: [String], defaults: UserDefaults = .standard) {
        let saved = saved(defaults)
        guard !saved.isEmpty else { return }
        save(reordered(saved, subset: ids.map(MusicProviderID.lxSource)), defaults: defaults)
    }

    /// The whole order after some of its sources were reordered among themselves (the Recommended Channels page shows
    /// only the channels): they take the places they held between the others, in their new order.
    public static func reordered(_ all: [MusicProviderID], subset: [MusicProviderID]) -> [MusicProviderID] {
        let members = Set(subset)
        var next = subset.filter(all.contains).makeIterator()
        return all.map { members.contains($0) ? (next.next() ?? $0) : $0 }
    }
}

extension MusicRoutes {
    /// The routes in the listener's order of sources: a stable sort by source, so each source's catalogs keep their
    /// recommended order. The first choices that run side by side are the routes of as many sources, from the top, as
    /// the recommended first choices had.
    public func arranged(_ user: [MusicProviderID]) -> MusicRoutes {
        guard !user.isEmpty else { return self }
        let order = MusicSearchOrder.merged(user, recommended: MusicSearchOrder.providers(in: self))
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let sorted = self.order.enumerated()
            .sorted { (rank[$0.element.provider] ?? .max, $0.offset) < (rank[$1.element.provider] ?? .max, $1.offset) }
            .map(\.element)
        let leading = Set(order.prefix(Set(self.order.prefix(primaries).map(\.provider)).count))
        return MusicRoutes(order: sorted, primaries: sorted.prefix { leading.contains($0.provider) }.count)
    }
}

extension LXSourceLibrary {
    /// Puts the sources in `ids`' order (Search Order); any not in it stay after, in their order.
    public func arrange(_ ids: [String]) {
        update { list in
            let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            list = list.enumerated().sorted { (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset) }.map(\.element)
        }
    }
}
